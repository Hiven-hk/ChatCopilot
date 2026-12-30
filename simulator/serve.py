"""阶段 A Windows 模拟运行环境（非 iOS 编译、非真机、非 IPA）。

一条命令启动：
    python simulator/serve.py

功能：
  1. 同源托管 index.html（高保真复刻 SwiftUI 主体 App + 键盘只读候选条模拟）。
  2. /api/* 进程内转发到真实 server/app.py Gateway（与 Swift 客户端同一契约、同一 SQLite）。
  3. /sim/outbox 模拟阶段 B 的 App Group 共享层（原子写 tmp+rename，主体写、键盘只读）。
  4. 全程仅绑定 127.0.0.1，不对外暴露；不签发任何证书、不产出 IPA。

所有请求日志只记录路径/状态/耗时/摘要，不记录对话明文。
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any

SIM_DIR = os.path.dirname(os.path.abspath(__file__))
PHASE_A_DIR = os.path.dirname(SIM_DIR)
SERVER_DIR = os.path.join(PHASE_A_DIR, "server")
GROUP_DIR = os.path.join(SIM_DIR, ".app_group")
OUTBOX_FILE = os.path.join(GROUP_DIR, "outbox.json")
sys.path.insert(0, SERVER_DIR)

from app import Gateway  # noqa: E402
from models import ApiError, now_iso, sha256_text, ulid  # noqa: E402

os.makedirs(GROUP_DIR, exist_ok=True)


def read_outbox() -> dict[str, Any]:
    try:
        with open(OUTBOX_FILE, "r", encoding="utf-8") as f:
            return json.load(f)
    except (FileNotFoundError, ValueError):
        return {"schema_version": "1", "active_conversation_id": None, "active_stage": None,
                "candidates": [], "updated_at": None, "source": "none"}


def write_outbox(payload: dict[str, Any]) -> dict[str, Any]:
    """原子写，模拟 App Group outbox 协议（05 §3.9）。"""
    data = {
        "schema_version": "1",
        "active_conversation_id": payload.get("active_conversation_id"),
        "active_stage": payload.get("active_stage"),
        "candidates": [
            {"id": c.get("id"), "text": c.get("text"), "styleTag": c.get("styleTag"),
             "stage": c.get("stage"), "origin": c.get("origin")}
            for c in (payload.get("candidates") or [])[:3]
        ],
        "updated_at": now_iso(),
        "source": "phaseA_host_simulator",
        "note": "只读展示；键盘不联网、不上传草稿、不调用生成接口（4.4.1）",
    }
    tmp = OUTBOX_FILE + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, separators=(",", ":"))
    os.replace(tmp, OUTBOX_FILE)
    return data


class SimHandler(BaseHTTPRequestHandler):
    gateway: Gateway
    events: list[dict[str, Any]]

    def log_message(self, fmt: str, *args: Any) -> None:
        return

    def _send(self, status: int, payload: Any, content_type: str = "application/json; charset=utf-8",
              extra_headers: dict[str, str] | None = None) -> None:
        if isinstance(payload, (dict, list)):
            data = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        else:
            data = payload if isinstance(payload, bytes) else str(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        for k, v in (extra_headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def _record(self, kind: str, path: str, status: int, ms: int, detail: str = "") -> None:
        self.events.insert(0, {
            "id": "ev_" + ulid()[:12],
            "time": time.strftime("%H:%M:%S"),
            "kind": kind,
            "path": path,
            "status": status,
            "ms": ms,
            "detail": detail,
            "digest": sha256_text(path)[:10],
        })
        del self.events[40:]

    def _dispatch(self, method: str) -> None:
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        started = time.monotonic()
        length = int(self.headers.get("Content-Length", "0") or "0")
        body_raw = self.rfile.read(min(length, 262144)) if length > 0 else b""

        # 静态页面
        if method == "GET" and path in ("/", "/index.html"):
            html = os.path.join(SIM_DIR, "index.html")
            if os.path.isfile(html):
                with open(html, "rb") as f:
                    self._send(200, f.read(), "text/html; charset=utf-8")
                self._record("UI", path, 200, int((time.monotonic() - started) * 1000))
                return
            self._send(404, {"code": 404, "message": "index.html 不存在"})
            return

        # 识别挑战纯逻辑核心（供页面 <script src> 加载；同时被 node --test 复用）
        if method == "GET" and path == "/challenge_core.js":
            js = os.path.join(SIM_DIR, "challenge_core.js")
            if os.path.isfile(js):
                with open(js, "rb") as f:
                    self._send(200, f.read(), "application/javascript; charset=utf-8")
                self._record("UI", path, 200, int((time.monotonic() - started) * 1000))
                return
            self._send(404, {"code": 404, "message": "challenge_core.js 不存在"})
            return

        # 模拟 App Group outbox：主体写、键盘只读
        if method == "GET" and path == "/sim/outbox":
            self._send(200, read_outbox())
            self._record("APP_GROUP", "outbox/read", 200, int((time.monotonic() - started) * 1000))
            return
        if method == "POST" and path == "/sim/outbox":
            try:
                body = json.loads(body_raw.decode("utf-8"))
                out = write_outbox(body)
                self._send(200, out)
                self._record("APP_GROUP", "outbox/atomic_write", 200,
                             int((time.monotonic() - started) * 1000), f"{len(out['candidates'])} 条候选")
            except (ValueError, UnicodeDecodeError):
                self._send(400, {"code": 40001, "message": "outbox 载荷非法"})
            return
        if method == "DELETE" and path == "/sim/outbox":
            write_outbox({"active_conversation_id": None, "active_stage": None, "candidates": []})
            self._send(200, {"cleared": True})
            self._record("APP_GROUP", "outbox/clear", 200, 0)
            return
        if method == "GET" and path == "/sim/events":
            self._send(200, {"events": self.events})
            return

        # 转发到真实阶段 A Gateway（同源，携带 host 类型头，与 Swift APIClient 同契约）
        if path.startswith("/api/"):
            real_path = path[len("/api"):]
            headers = dict(self.headers)
            headers.setdefault("X-Client-Type", "host")
            headers.setdefault("X-Schema-Version", "1")
            headers.setdefault("X-App-Version", "0.1.0-phaseA")
            headers.setdefault("X-Device-Id", "sim-windows-001")
            headers.setdefault("X-Request-Id", "req_" + ulid())
            headers.setdefault("Authorization", "Bearer dev-local-phase-a")
            # 仅本机模拟环境：若未经显式鉴权，补充开发令牌以便直接体验
            if not headers.get("Authorization"):
                headers["Authorization"] = "Bearer dev-local-phase-a"
            request_id = headers["X-Request-Id"]
            try:
                status, payload, degraded = self.gateway.handle(
                    request_id, method, real_path, headers, body_raw,
                )
                self._record("API", real_path, status, int((time.monotonic() - started) * 1000),
                             f"degraded={degraded}" + (f" code={payload.get('code')}" if status >= 400 else ""))
                self._send(status, payload, extra_headers={"X-Degraded-Mode": degraded,
                                                           "X-Request-Id": request_id})
            except ApiError as e:
                status = e.status
                payload = e.body(request_id)
                self.gateway.store.write_audit(request_id, headers.get("X-Device-Id", "sim"),
                                               real_path, status, sha256_text(body_raw.decode("utf-8", errors="ignore")))
                self._record("API", real_path, status, int((time.monotonic() - started) * 1000),
                             f"code={e.code}")
                self._send(status, payload, extra_headers={"X-Request-Id": request_id})
            except Exception:
                status = 500
                self._record("API", real_path, status, int((time.monotonic() - started) * 1000), "internal")
                self._send(500, {"code": 50001, "message": "模拟服务内部异常", "request_id": request_id})
            return

        self._send(404, {"code": 40001, "message": "未知模拟路径"})

    def do_GET(self) -> None:
        self._dispatch("GET")

    def do_POST(self) -> None:
        self._dispatch("POST")

    def do_DELETE(self) -> None:
        self._dispatch("DELETE")


def main() -> None:
    parser = argparse.ArgumentParser(description="阶段 A Windows 高保真模拟运行环境")
    parser.add_argument("--port", type=int, default=8790)
    parser.add_argument("--host", default="127.0.0.1")
    args = parser.parse_args()

    SimHandler.gateway = Gateway()
    SimHandler.events = []
    server = ThreadingHTTPServer((args.host, args.port), SimHandler)
    print(f"[SIM] 阶段 A 模拟环境已启动：http://{args.host}:{args.port}")
    print("[SIM] 说明：这是 Windows 侧的交互与契约模拟，不是 iOS 编译、不是真机、不是 IPA。")
    print("[SIM] 日志仅记录路径/状态/摘要，不记录对话明文。Ctrl+C 退出。")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
        SimHandler.gateway.store.close()


if __name__ == "__main__":
    main()

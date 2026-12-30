"""Windows 模拟器端到端契约验收（真实 HTTP 调用 serve.py）。

运行：python simulator/test_simulator.py
说明：验证交互页面、Swift APIClient 契约、安全门控、App Group outbox 只读链路；
不验证 iOS 编译、真机权限、键盘内存或签名。
"""
from __future__ import annotations

import json
import sys
import time
import unittest
import urllib.error
import urllib.request

BASE = "http://127.0.0.1:8790"
DEV_TOKEN = "dev-local-phase-a"
RUN_ID = str(int(time.time() * 1000))
DEVICE_ID = "sim-windows-" + RUN_ID
CONSENT = {"context_upload": True, "history_retention_days": 7, "corpus_opt_in": False}
_seq = 0


def req(method: str, path: str, body: dict | None = None, headers: dict | None = None):
    global _seq
    _seq += 1
    hdr = {
        "X-Client-Type": "host", "X-App-Version": "0.1.0-phaseA",
        "X-Schema-Version": "1", "X-Device-Id": DEVICE_ID,
        "X-Request-Id": f"req_sim_{RUN_ID}_{_seq}", "Content-Type": "application/json; charset=utf-8",
        "Authorization": "Bearer " + DEV_TOKEN,
    }
    if body is not None:
        hdr["Idempotency-Key"] = f"idem_sim_{RUN_ID}_{_seq}"
    extra = dict(headers or {})
    if "Idempotency-Key" in extra:
        extra["Idempotency-Key"] = extra["Idempotency-Key"] + "_" + RUN_ID
    hdr.update(extra)
    data = json.dumps(body, ensure_ascii=False).encode("utf-8") if body is not None else None
    r = urllib.request.Request(BASE + path, data=data, headers=hdr, method=method)
    try:
        with urllib.request.urlopen(r, timeout=10) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8")), dict(resp.headers)
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read().decode("utf-8")), dict(e.headers)


class SimulatorE2ETests(unittest.TestCase):
    def test_01_page_and_health(self):
        with urllib.request.urlopen(BASE + "/", timeout=5) as r:
            html = r.read().decode("utf-8")
        self.assertEqual(r.status, 200)
        self.assertIn("Windows 模拟环境", html)
        self.assertIn("演练样例", html)
        s, b, _ = req("GET", "/api/healthz")
        self.assertEqual(s, 200)
        self.assertEqual(b["status"], "ok")
        self.assertEqual(b["approved_corpus_count"], 0)

    def test_02_swift_contract_candidates_and_outbox(self):
        body = {
            "conversation_id": "conv_sim_001",
            "target_message": {"text": "最近工作忙不忙呀？", "source": "userPaste"},
            "recent_messages": [{"role": "counterpart", "text": "你好呀，刚认识～", "created_at": "2026-12-26T10:00:00+08:00"}],
            "stage_hint": None,
            "tone_profile": {"warmth": 0.7, "humor": 0.4, "directness": 0.6, "formality": 0.3, "presetName": "自然轻松"},
            "candidate_count": 5, "scenario": "A", "consent": CONSENT, "client_budget_ms": 8000,
        }
        s, b, h = req("POST", "/api/v1/replies/candidates", body, {"Idempotency-Key": "idem_sim_cand_1"})
        self.assertEqual(s, 200, b)
        self.assertEqual(len(b["candidates"]), 5)
        self.assertIn("analysis", b)
        self.assertIn("signals", b["analysis"])
        self.assertIsInstance(b["candidates"][0].get("score"), float)
        self.assertIn(b["stage"]["stage"], ("S1", "S2", "S3", "S4", "UNKNOWN"))
        self.assertEqual(b["rag_status"], "empty")
        self.assertEqual(b["degraded_mode"], "rag_only")
        # 主体 App 写入模拟 App Group outbox
        so, _, _ = req("POST", "/sim/outbox", {
            "active_conversation_id": b["conversation_id"],
            "active_stage": b["stage"]["stage"],
            "candidates": b["candidates"][:3],
        })
        self.assertEqual(so, 200)
        sg, out, _ = req("GET", "/sim/outbox")
        self.assertEqual(sg, 200)
        self.assertEqual(len(out["candidates"]), 3)
        self.assertEqual(out["source"], "phaseA_host_simulator")
        # 反馈链路
        sf, _, _ = req("POST", "/api/v1/feedback", {
            "conversation_id": b["conversation_id"], "candidate_id": b["candidates"][0]["id"],
            "action": "copied", "reason_codes": [], "stage": b["stage"]["stage"],
            "consent": {"corpus_opt_in": False},
        }, {"Idempotency-Key": "idem_sim_fb_1"})
        self.assertEqual(sf, 202)

    def test_03_safety_and_keyboard_direct_blocked(self):
        body = {
            "target_message": {"text": "不想聊了，别再发消息给我", "source": "userPaste"},
            "recent_messages": [], "scenario": "A", "consent": CONSENT,
        }
        s, b, _ = req("POST", "/api/v1/replies/candidates", body, {"Idempotency-Key": "idem_sim_block_1"})
        self.assertEqual(s, 422)
        self.assertIn(b["code"], (42201, 42202))
        # 未同意上云
        s2, b2, _ = req("POST", "/api/v1/replies/candidates", {
            "target_message": {"text": "最近忙吗", "source": "userPaste"},
            "scenario": "A", "consent": {"context_upload": False},
        }, {"Idempotency-Key": "idem_sim_noconsent"})
        self.assertEqual((s2, b2["code"]), (403, 40302))
        # 键盘直连严格禁止
        s3, b3, _ = req("POST", "/api/v1/replies/candidates", body,
                        {"X-Client-Type": "keyboard", "Idempotency-Key": "idem_sim_kb"})
        self.assertEqual((s3, b3["code"]), (403, 40301))

    def test_04_events_visible(self):
        s, b, _ = req("GET", "/sim/events")
        self.assertEqual(s, 200)
        kinds = {e["kind"] for e in b["events"]}
        self.assertIn("API", kinds)
        self.assertIn("APP_GROUP", kinds)

    def test_05_challenge_assets_served(self):
        """识别挑战：页面挂载点 + 纯逻辑核心脚本可被同源加载。"""
        with urllib.request.urlopen(BASE + "/", timeout=5) as r:
            html = r.read().decode("utf-8")
        self.assertIn('id="challengeCard"', html)
        self.assertIn('src="challenge_core.js"', html)
        self.assertIn("startChallenge", html)
        self.assertIn("renderChallenge", html)
        with urllib.request.urlopen(BASE + "/challenge_core.js", timeout=5) as r:
            js = r.read().decode("utf-8")
            ctype = r.headers.get("Content-Type", "")
        self.assertEqual(r.status, 200)
        self.assertIn("javascript", ctype)
        for marker in ("newSession", "answer", "grade", "pickHealthy", "spotTactic", "identifySignal"):
            self.assertIn(marker, js)
        # 题库内容与边界：只识别套路，不含露骨描写或绕过拒绝的话术
        self.assertIn("绕过拒绝", js)
        self.assertIn("露骨内容请求", js)
        self.assertNotIn("裸照", js)


if __name__ == "__main__":
    unittest.main(verbosity=2)

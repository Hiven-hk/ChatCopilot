"""阶段 A API Gateway（M4）：8 个 HTTPS/JSON 接口、鉴权、幂等、限流、脱敏审计。

生产部署必须在前置 Nginx/Caddy  terminating TLS 1.2+；本模块仅监听 127.0.0.1。
"""
from __future__ import annotations

import json
import os
import sys
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Optional

from config import SETTINGS
from llm import generate_candidates
from models import ApiError, ConsentFlags, Message, StagePrediction, ToneProfile, now_iso, sha256_text, to_json, ulid
from rag import retrieve
from ranking import rank_candidates
from safety import check_input, check_output, raise_if_blocked
from stage import classify
from store import Store

DEV_TOKEN = "dev-local-phase-a"
ADMIN_TOKEN = os.getenv("ADMIN_TOKEN", "dev-local-admin")
_rate_buckets: dict[str, list[float]] = {}


class Gateway:
    def __init__(self, store: Optional[Store] = None):
        self.store = store or Store()

    def check_rate(self, device_id: str, scenario: str) -> None:
        now = time.monotonic()
        limit = 4 if scenario == "A" else SETTINGS.rate_limit_per_min
        bucket = [t for t in _rate_buckets.get(device_id, []) if now - t < 60]
        if len(bucket) >= limit:
            _rate_buckets[device_id] = bucket
            raise ApiError(42901, "请求过于频繁，请稍后再试", retryable=True, status=429)
        bucket.append(now)
        _rate_buckets[device_id] = bucket

    def _auth(self, headers: dict[str, str]) -> str:
        ctype = headers.get("X-Client-Type", "")
        if ctype != "host":
            raise ApiError(40301, "未授权客户端类型（v1 键盘直连禁用）", status=403)
        if headers.get("X-Schema-Version", "1") != "1":
            raise ApiError(40001, "不支持的 X-Schema-Version", status=400)
        auth = headers.get("Authorization", "")
        device_id = headers.get("X-Device-Id", "")
        if not device_id or len(device_id) > 128:
            raise ApiError(40001, "缺少或非法的 X-Device-Id", status=400)
        if auth.startswith("Bearer "):
            token = auth[7:]
            if token == DEV_TOKEN and SETTINGS.is_loopback and SETTINGS.dev_allow_local_token:
                return device_id
            if self.store.verify_device_token(token, device_id):
                return device_id
            raise ApiError(40102, "令牌过期或未配对", status=401)
        raise ApiError(40101, "未配对，请先完成设备配对", status=401)

    @staticmethod
    def _require_idem(headers: dict[str, str]) -> str:
        key = headers.get("Idempotency-Key", "")
        if not key or len(key) > 128:
            raise ApiError(40001, "写接口必须携带 Idempotency-Key", status=400)
        return key

    @staticmethod
    def _pick(c: dict[str, Any], snake: str, camel: str, default: Any = None) -> Any:
        """05 契约与 Swift 客户端使用 snake_case；兼容早期 camelCase 自测载荷。"""
        if snake in c:
            return c[snake]
        if camel in c:
            return c[camel]
        return default

    @classmethod
    def _consent_from(cls, body: dict[str, Any]) -> ConsentFlags:
        c = body.get("consent") or {}
        if not isinstance(c, dict):
            raise ApiError(40001, "consent 必须为对象", status=400)
        days = cls._pick(c, "history_retention_days", "historyRetentionDays", SETTINGS.default_retention_days)
        if days not in (0, 7, 30):
            raise ApiError(40001, "history_retention_days 仅允许 0/7/30", status=400)
        policy = cls._pick(c, "accepted_policy_version", "acceptedPolicyVersion")
        return ConsentFlags(
            contextUpload=bool(cls._pick(c, "context_upload", "contextUpload", False)),
            historyRetentionDays=days,
            corpusOptIn=bool(cls._pick(c, "corpus_opt_in", "corpusOptIn", False)),
            acceptedPolicyVersion=str(policy) if policy is not None else None,
        )

    @staticmethod
    def _tone_from(body: dict[str, Any]) -> ToneProfile:
        t = body.get("tone_profile") or {}
        def clamp(key: str, default: float) -> float:
            v = t.get(key, default)
            try:
                return max(0.0, min(1.0, float(v)))
            except (TypeError, ValueError):
                raise ApiError(40001, f"tone_profile.{key} 非法", status=400) from None
        return ToneProfile(
            id="tone_custom", warmth=clamp("warmth", 0.7), humor=clamp("humor", 0.4),
            directness=clamp("directness", 0.6), formality=clamp("formality", 0.3),
            presetName=str(t.get("presetName", "自然轻松"))[:24],
        )

    @staticmethod
    def _clip_context(recent: list[dict[str, Any]], scenario: str) -> tuple[list[dict[str, Any]], bool]:
        max_n = SETTINGS.a_max_messages if scenario == "A" else SETTINGS.k_max_messages
        max_c = SETTINGS.a_max_chars if scenario == "A" else SETTINGS.k_max_chars
        clipped = recent[-max_n:]
        total = 0
        kept: list[dict[str, Any]] = []
        for m in reversed(clipped):
            text = str(m.get("text", ""))[:SETTINGS.message_max_chars]
            if total + len(text) > max_c:
                break
            kept.append({"role": m.get("role", "counterpart"), "text": text,
                         "created_at": m.get("created_at", now_iso())})
            total += len(text)
        kept.reverse()
        return kept, len(kept) < len(recent)

    def handle(self, request_id: str, method: str, path: str,
               headers: dict[str, str], body_raw: bytes) -> tuple[int, dict[str, Any], str]:
        path = urllib.parse.urlparse(path).path
        body: dict[str, Any] = {}
        if body_raw:
            try:
                body = json.loads(body_raw.decode("utf-8"))
                if not isinstance(body, dict):
                    raise ValueError("body must be object")
            except (UnicodeDecodeError, json.JSONDecodeError, ValueError):
                raise ApiError(40001, "请求体不是合法 JSON 对象", status=400) from None

        # 健康检查：不需令牌、不记录请求体
        if method == "GET" and path == "/healthz":
            corpus_count = len(self.store.list_approved_corpus())
            return 200, {"status": "ok", "schema_version": SETTINGS.schema_version,
                         "rule_version": SETTINGS.rule_version,
                         "approved_corpus_count": corpus_count, "time": now_iso()}, "none"

        # 设备配对（主体 App；一次性配对码，服务端只存哈希）
        if method == "POST" and path == "/v1/auth/pair":
            code = str(body.get("pairing_code", "")).strip()
            device_id = str(body.get("device_id", "")).strip()
            if not code or not device_id:
                raise ApiError(40001, "pairing_code 与 device_id 必填", status=400)
            if not self.store.verify_pairing_code(code):
                raise ApiError(40101, "配对码无效、已过期或尝试次数超限", status=401)
            token = self.store.issue_device_token(device_id)
            return 200, {"device_session_token": token, "expires_in": SETTINGS.device_token_ttl_seconds,
                         "device_id": device_id}, "none"

        # 管理端语料入库
        if method == "POST" and path == "/v1/admin/corpus":
            if headers.get("X-Admin-Token") != ADMIN_TOKEN:
                raise ApiError(40301, "管理端未授权", status=403)
            return self._admin_corpus(body)

        device_id = self._auth(headers)
        digest = sha256_text(body_raw.decode("utf-8", errors="ignore"))

        if method == "POST" and path == "/v1/replies/candidates":
            return self._candidates(request_id, device_id, headers, body, digest)
        if method == "POST" and path == "/v1/context/sync":
            return self._context_sync(request_id, device_id, headers, body, digest)
        if method == "POST" and path == "/v1/stage/classify":
            return self._stage_classify(request_id, device_id, headers, body, digest)
        if method == "POST" and path == "/v1/feedback":
            return self._feedback(request_id, device_id, headers, body, digest)
        if method == "GET" and path.startswith("/v1/conversations/") and path.endswith("/messages"):
            conv_id = path.split("/")[3]
            return self._history(request_id, device_id, conv_id, urllib.parse.parse_qs(urllib.parse.urlparse(path).query))
        raise ApiError(40001, "未知接口", status=404)

    def _admin_corpus(self, body: dict[str, Any]) -> tuple[int, dict[str, Any], str]:
        text = str(body.get("text", "")).strip()
        license_uri = str(body.get("licenseEvidenceUri", "")).strip()
        consent = body.get("consentRecord") or {}
        if not text or len(text) > SETTINGS.candidate_max_chars:
            raise ApiError(40001, "语料文本为空或超长", status=400)
        if not license_uri or not isinstance(consent, dict) or not consent:
            raise ApiError(40001, "缺少 licenseEvidenceUri 或 consentRecord，拒收入库", status=400)
        # 入库也过前置门控，未授权原文不得进入检索库
        verdict = check_input(text)
        if verdict.verdict != "allow":
            raise ApiError(42201, "语料未通过安全合规检查",
                           details={"reason_codes": verdict.reasonCodes}, status=422)
        eligible = body.get("safetyStatus") == "approved" and bool(body.get("eligibleForRetrieval"))
        cid = self.store.add_corpus_item({
            "text": text,
            "sourceType": body.get("sourceType", "originalAuthoring"),
            "sourceRef": str(body.get("sourceRef", ""))[:64],
            "licenseEvidenceUri": license_uri,
            "consentRecord": consent,
            "stage": body.get("stage", "UNKNOWN"),
            "sceneTags": body.get("sceneTags", []),
            "toneTags": body.get("toneTags", []),
            "qualityScore": body.get("qualityScore"),
            "safetyStatus": body.get("safetyStatus", "pendingReview"),
            "eligibleForRetrieval": eligible,
        })
        return 201, {"corpus_item_id": cid, "eligible_for_retrieval": eligible}, "none"

    def _candidates(self, request_id: str, device_id: str, headers: dict[str, str],
                    body: dict[str, Any], digest: str) -> tuple[int, dict[str, Any], str]:
        idem = self._require_idem(headers)
        cached = self.store.get_idempotent(device_id, idem)
        if cached is not None:
            return 200, cached, cached.get("degraded_mode", "none")

        scenario = str(body.get("scenario", "A"))
        if scenario not in ("A", "K"):
            raise ApiError(40001, "scenario 仅允许 A/K", status=400)
        self.check_rate(device_id, scenario)

        consent = self._consent_from(body)
        if not consent.contextUpload:
            raise ApiError(40302, "用户未授权上下文上云，请切本机模板",
                           details={"safe_alternative": "本地推荐（未发送任何内容）"}, status=403)

        target = body.get("target_message") or {}
        target_text = str(target.get("text", "")).strip()
        if not target_text or len(target_text) > SETTINGS.message_max_chars:
            raise ApiError(40001, "target_message.text 为空或超过 2000 字", status=400)
        conv_id = str(body.get("conversation_id") or "").strip()
        if not conv_id:
            conv_id = "conv_" + ulid()

        recent_raw = body.get("recent_messages") or []
        if not isinstance(recent_raw, list):
            raise ApiError(40001, "recent_messages 必须为数组", status=400)
        recent, was_clipped = self._clip_context(recent_raw, scenario)
        recent_texts = [str(m["text"]) for m in recent]
        combined = "\n".join([*recent_texts, target_text])
        tone = self._tone_from(body)
        count = int(body.get("candidate_count", SETTINGS.candidate_count_a if scenario == "A" else SETTINGS.candidate_count_k))
        count = max(1, min(count, SETTINGS.candidate_count_a if scenario == "A" else SETTINGS.candidate_count_k))

        # 1) 前置确定性安全拦截（先于阶段识别）
        input_verdict = check_input(combined)
        raise_if_blocked(input_verdict, "input")

        # 2) 阶段识别（人工覆盖优先）
        hint_raw = body.get("stage_hint")
        hint: Optional[StagePrediction] = None
        if isinstance(hint_raw, dict) and hint_raw.get("stage"):
            hint = StagePrediction(str(hint_raw["stage"]), float(hint_raw.get("confidence", 1.0)),
                                   str(hint_raw.get("source", "manual")), [])
        prediction, analysis = classify(target_text, recent_texts, hint)

        # 3) RAG 检索（不可用时降级空集）
        hits, rag_status, degraded = retrieve(self.store, target_text, prediction.stage, scenario)

        # 4) LLM 生成（产物原创，不照搬语料原文）
        started = time.monotonic()
        style = str(body.get("style", "auto"))
        texts, styles, provider, knowledge_tags = generate_candidates(
            target_text, recent_texts, prediction.stage, tone, count, hits, analysis, style=style,
        )
        texts, styles, scores = rank_candidates(texts, styles, target_text, prediction.stage, tone)
        latency_ms = int((time.monotonic() - started) * 1000)

        # 5) 输出安全过滤 + M1–M6 门控
        output_verdict = check_output(texts, prediction.stage, analysis)
        raise_if_blocked(output_verdict, "output")

        created_at = now_iso()
        from datetime import datetime, timedelta
        expires_iso = (datetime.now().astimezone() + timedelta(seconds=SETTINGS.candidate_ttl_seconds)).isoformat(timespec="seconds")
        retrieved_ids = [h.id for h in hits][:SETTINGS.max_retrieved_ids_a if scenario == "A" else SETTINGS.max_retrieved_ids_k]

        candidates = []
        for i, text in enumerate(texts):
            candidates.append({
                "id": "cand_" + ulid(),
                "conversationId": conv_id,
                "text": text,
                "styleTag": styles[i] if i < len(styles) else "自然回应",
                "stage": prediction.stage,
                "origin": "aiCloud" if provider != "deterministic_mock" else "localTemplate",
                "confidence": round(0.85 - 0.03 * i, 2),
                "score": scores[i] if i < len(scores) else None,
                "retrievedCorpusIds": retrieved_ids,
                "safetyVerdict": {
                    "verdict": "allow", "checkedLayers": output_verdict.checkedLayers,
                    "reasonCodes": [], "ruleVersion": SETTINGS.rule_version, "createdAt": created_at,
                },
                "createdAt": created_at,
                "expiresAt": expires_iso,
            })
            if provider == "deterministic_mock":
                # 演练/自测模式明确标「本地推荐」，不伪装成在线大模型生成
                candidates[-1]["origin"] = "localTemplate"

        response: dict[str, Any] = {
            "request_id": request_id,
            "conversation_id": conv_id,
            "context_snapshot_id": body.get("context_snapshot_id") or ("ctx_" + ulid()),
            "stage": {"stage": prediction.stage, "confidence": prediction.confidence,
                      "source": prediction.source, "rationale_codes": prediction.rationaleCodes},
            "analysis": {"signals": analysis.signals, "scenes": analysis.scenes, "risk": analysis.risk},
            "safety": {"verdict": "allow", "checked_layers": output_verdict.checkedLayers,
                       "verdict_id": output_verdict.id, "rule_version": SETTINGS.rule_version},
            "candidates": candidates,
            "rag_status": rag_status,
            "degraded_mode": degraded,
            "model_meta": {"provider": provider, "template_version": SETTINGS.prompt_template_version,
                           "latency_ms": latency_ms, "context_clipped": was_clipped,
                           "style": style, "knowledge_tags": knowledge_tags},
        }

        # 落库（仅同意上云的会话）
        self.store.upsert_conversation(conv_id, prediction.stage,
                                       {"warmth": tone.warmth, "humor": tone.humor,
                                        "directness": tone.directness, "formality": tone.formality},
                                       consent.historyRetentionDays)
        self.store.save_messages(conv_id, [
            {"id": "msg_" + ulid(), "role": "counterpart", "text": target_text,
             "source": str(target.get("source", "userPaste")), "createdAt": created_at, "stage": prediction.stage}
        ])
        self.store.save_candidates(candidates)
        self.store.put_idempotent(device_id, idem, response)
        self.store.write_audit(request_id, device_id, "/v1/replies/candidates", 200, digest)
        return 200, response, degraded

    def _context_sync(self, request_id: str, device_id: str, headers: dict[str, str],
                      body: dict[str, Any], digest: str) -> tuple[int, dict[str, Any], str]:
        self._require_idem(headers)
        scenario = str(body.get("scenario", "A"))
        consent = self._consent_from(body)
        if not consent.contextUpload:
            raise ApiError(40302, "用户未授权上下文上云", status=403)
        target_text = str((body.get("target_message") or {}).get("text", "")).strip()
        recent, clipped = self._clip_context(body.get("recent_messages") or [], scenario)
        snapshot_text = "\n".join([*(str(m["text"]) for m in recent), target_text])
        prediction, analysis = classify(target_text, [str(m["text"]) for m in recent], None) if target_text else (None, None)
        self.store.write_audit(request_id, device_id, "/v1/context/sync", 200, digest)
        return 200, {
            "context_snapshot_id": "ctx_" + ulid(),
            "digest": sha256_text(snapshot_text),
            "message_count": len(recent) + (1 if target_text else 0),
            "clipped": clipped,
            "stage": prediction.stage if prediction else "UNKNOWN",
            "signals": analysis.signals if analysis else [],
            "scenes": analysis.scenes if analysis else [],
            "risk": analysis.risk if analysis else "R0",
        }, "none"

    def _stage_classify(self, request_id: str, device_id: str, headers: dict[str, str],
                        body: dict[str, Any], digest: str) -> tuple[int, dict[str, Any], str]:
        self._require_idem(headers)
        if not self._consent_from(body).contextUpload:
            raise ApiError(40302, "用户未授权上下文上云", status=403)
        target_text = str((body.get("target_message") or {}).get("text", "")).strip()
        if not target_text:
            raise ApiError(40001, "target_message.text 为空", status=400)
        recent = [str(m.get("text", "")) for m in (body.get("recent_messages") or [])]
        hint_raw = body.get("stage_hint")
        hint = StagePrediction(str(hint_raw["stage"]), 1.0, "manual", []) if isinstance(hint_raw, dict) and hint_raw.get("stage") else None
        prediction, analysis = classify(target_text, recent, hint)
        self.store.write_audit(request_id, device_id, "/v1/stage/classify", 200, digest)
        return 200, {
            "stage": {"stage": prediction.stage, "confidence": prediction.confidence,
                      "source": prediction.source, "rationale_codes": prediction.rationaleCodes},
            "signals": analysis.signals, "scenes": analysis.scenes, "risk": analysis.risk,
        }, "none"

    def _feedback(self, request_id: str, device_id: str, headers: dict[str, str],
                  body: dict[str, Any], digest: str) -> tuple[int, dict[str, Any], str]:
        self._require_idem(headers)
        action = str(body.get("action", ""))
        if action not in ("copied", "inserted", "accepted", "rejected", "reported"):
            raise ApiError(40001, "非法 feedback.action", status=400)
        ev = {
            "id": "fb_" + ulid(),
            "conversationId": str(body.get("conversation_id", "")),
            "candidateId": str(body.get("candidate_id", "")),
            "action": action,
            "reasonCodes": [str(x) for x in (body.get("reason_codes") or [])][:8],
            "stage": str(body.get("stage", "UNKNOWN"))[:8],
            "corpusOptIn": bool(self._pick(body.get("consent") or {}, "corpus_opt_in", "corpusOptIn", False)),
            "createdAt": now_iso(),
        }
        if not ev["conversationId"] or not ev["candidateId"]:
            raise ApiError(40001, "feedback 必须含 conversation_id 与 candidate_id", status=400)
        self.store.save_feedback(ev)
        self.store.write_audit(request_id, device_id, "/v1/feedback", 202, digest)
        return 202, {"feedback_id": ev["id"], "received": True}, "none"

    def _history(self, request_id: str, device_id: str, conv_id: str,
                 qs: dict[str, list[str]]) -> tuple[int, dict[str, Any], str]:
        try:
            limit = int(qs.get("limit", ["50"])[0])
        except ValueError:
            raise ApiError(40001, "limit 非法", status=400) from None
        cursor = qs.get("cursor", [None])[0]
        result = self.store.get_messages(conv_id, limit=limit, cursor=cursor)
        self.store.write_audit(request_id, device_id, "/v1/conversations/{id}/messages", 200,
                               sha256_text(conv_id))
        return 200, {"conversation_id": conv_id, **result}, "none"


class Handler(BaseHTTPRequestHandler):
    gateway: Gateway

    def log_message(self, fmt: str, *args: Any) -> None:
        # 禁用默认访问日志（可能含请求路径与参数）；审计走脱敏 audit_log
        return

    def _dispatch(self, method: str) -> None:
        request_id = self.headers.get("X-Request-Id") or ("req_" + ulid())
        degraded = "none"
        length = int(self.headers.get("Content-Length", "0") or "0")
        body_raw = self.rfile.read(min(length, 262144)) if length > 0 else b""
        device_id = self.headers.get("X-Device-Id", "unknown")
        status = 200
        try:
            status, payload, degraded = self.gateway.handle(
                request_id, method, self.path, dict(self.headers), body_raw,
            )
        except ApiError as e:
            status = e.status
            payload = e.body(request_id)
            if self.path.startswith("/healthz") is False:
                self.gateway.store.write_audit(request_id, device_id, self.path.split("?")[0],
                                               status, sha256_text(body_raw.decode("utf-8", errors="ignore")))
        except Exception:
            # 不回显堆栈与原文
            status = 500
            payload = ApiError(50001, "服务内部异常", retryable=True, status=500).body(request_id)
            self.gateway.store.write_audit(request_id, device_id, self.path.split("?")[0], status, "internal")
        data = to_json(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("X-Request-Id", request_id)
        self.send_header("X-Degraded-Mode", degraded)
        self.send_header("X-Schema-Version", SETTINGS.schema_version)
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self) -> None:
        self._dispatch("GET")

    def do_POST(self) -> None:
        self._dispatch("POST")


def make_server(gateway: Optional[Gateway] = None, host: Optional[str] = None, port: Optional[int] = None) -> ThreadingHTTPServer:
    Handler.gateway = gateway or Gateway()
    return ThreadingHTTPServer((host or SETTINGS.host, port or SETTINGS.port), Handler)

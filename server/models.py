"""核心数据结构与统一错误体（对齐 05-engineering-architecture.md §4）。

所有 ID 为 ULID 风格字符串；时间为 ISO-8601 带时区；不含密码/私钥/Apple ID 字段。
"""
from __future__ import annotations

import hashlib
import json
import os
import time
from dataclasses import asdict, dataclass, field
from datetime import datetime, timezone
from typing import Any, Optional

# Crockford Base32，ULID 时间前缀（48bit 毫秒）+ 80bit 随机
_CROCKFORD = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"


def ulid() -> str:
    ts = int(time.time() * 1000)
    prefix = "".join(_CROCKFORD[(ts >> (5 * (9 - i))) & 31] for i in range(10))
    suffix = "".join(_CROCKFORD[b & 31] for b in os.urandom(16))
    return prefix + suffix


def now_iso() -> str:
    return datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")


def sha256_text(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def to_json(obj: Any) -> str:
    def default(o: Any) -> Any:
        if hasattr(o, "__dataclass_fields__"):
            return asdict(o)
        raise TypeError(f"Not serializable: {type(o)}")
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":"), default=default)


class ApiError(Exception):
    """统一错误体：code/message/request_id/retryable/details。"""

    def __init__(self, code: int, message: str, retryable: bool = False,
                 details: Optional[dict[str, Any]] = None, status: int = 400):
        super().__init__(message)
        self.code = code
        self.message = message
        self.retryable = retryable
        self.details = details or {}
        self.status = status

    def body(self, request_id: str) -> dict[str, Any]:
        return {
            "code": self.code,
            "message": self.message,
            "request_id": request_id,
            "retryable": self.retryable,
            "details": self.details,
        }


# 15 项错误码（05 §3.3）
ERROR_CODES = {
    40001: "参数校验失败",
    40002: "上下文超长（自动裁剪重试一次）",
    40003: "非法阶段",
    40101: "未配对",
    40102: "令牌过期",
    40301: "未授权客户端类型（v1 键盘直连禁用）",
    40302: "用户未授权上云（切本机模板）",
    40901: "幂等键冲突",
    42201: "输入安全拒绝",
    42202: "输出安全拒绝",
    42901: "限流",
    50001: "上游大模型异常",
    50002: "RAG 不可用",
    50301: "降级成功",
    50401: "上游超时",
}


@dataclass
class ConsentFlags:
    contextUpload: bool = False
    historyRetentionDays: int = 7
    corpusOptIn: bool = False
    acceptedPolicyVersion: Optional[str] = None
    acceptedAt: Optional[str] = None


@dataclass
class ToneProfile:
    id: str = "tone_default_01"
    warmth: float = 0.7
    humor: float = 0.4
    directness: float = 0.6
    formality: float = 0.3
    presetName: str = "自然轻松"


@dataclass
class Message:
    id: str
    conversationId: str
    role: str  # counterpart | self | system
    text: str
    source: str  # userPaste | userTyped | keyboardDraft | server
    createdAt: str
    stage: Optional[str] = None


@dataclass
class StagePrediction:
    stage: str
    confidence: float
    source: str  # manual | rule | model
    rationaleCodes: list[str] = field(default_factory=list)


@dataclass
class SafetyVerdict:
    id: str
    verdict: str  # allow | replace | reject
    checkedLayers: list[str]
    reasonCodes: list[str]
    safeAlternative: Optional[str] = None
    ruleVersion: str = "rules_20261226_v1"
    createdAt: str = field(default_factory=now_iso)


@dataclass
class CandidateReply:
    id: str
    conversationId: str
    text: str
    styleTag: str
    stage: str
    origin: str  # aiCloud | localCache | localTemplate
    confidence: float
    retrievedCorpusIds: list[str]
    safetyVerdict: SafetyVerdict
    createdAt: str
    expiresAt: str


@dataclass
class ContextSnapshot:
    id: str
    conversationId: str
    recentMessages: list[Message]
    targetMessage: Optional[Message]
    keyboardDraft: Optional[str]
    stageHint: Optional[StagePrediction]
    capturedAt: str
    digest: str

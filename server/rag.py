"""RAG 检索（M6）：结构化过滤 + 中文 Bigram 词法召回 + 重排。

阶段 A 语料授权登记为 0（04 §2.2），检索库为空时标 rag_only 并允许 LLM 独立生成（A3）。
向量索引接口预留给阶段 D；本模块零外部依赖。
"""
from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Any, Optional

from config import SETTINGS
from store import Store


@dataclass
class RagHit:
    id: str
    text: str
    score: float
    stage: str
    licenseEvidenceUri: str


def _bigrams(text: str) -> set[str]:
    clean = re.sub(r"[\s\W_]+", "", text.lower())
    if len(clean) < 2:
        return {clean} if clean else set()
    return {clean[i:i + 2] for i in range(len(clean) - 1)}


def _similarity(a: set[str], b: set[str]) -> float:
    if not a or not b:
        return 0.0
    return len(a & b) / len(a | b)


def retrieve(store: Store, query: str, stage: str, scenario: str) -> tuple[list[RagHit], str, str]:
    """返回 (命中列表, rag_status, degraded_mode)。"""
    if not SETTINGS.rag_enabled:
        return [], "unavailable", "rag_only"
    try:
        approved = store.list_approved_corpus()
    except Exception:
        return [], "unavailable", "rag_only"
    if not approved:
        return [], "empty", "rag_only"

    q = _bigrams(query)
    hits: list[RagHit] = []
    for item in approved:
        # 结构化过滤：阶段一致或通用（UNKNOWN）
        if item["stage"] not in (stage, "UNKNOWN"):
            continue
        score = _similarity(q, _bigrams(item["text"]))
        if score > 0.05:
            hits.append(RagHit(
                id=item["id"], text=item["text"], score=round(score, 4),
                stage=item["stage"], licenseEvidenceUri=item["licenseEvidenceUri"],
            ))
    hits.sort(key=lambda h: -h.score)
    limit = SETTINGS.rag_top_k if scenario == "K" else SETTINGS.rag_top_k + 1
    hits = hits[:limit]
    if not hits:
        return [], "empty", "rag_only"
    return hits, "hit", "none"

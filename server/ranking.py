"""候选评分、去重与排序（对齐 03-numeric-framework.md §3 与 05 §3.1）。

评分公式（先验权重，需 600–1000 条分层标注离线校准，当前非实测）：
    S(c) = [0.25 s_stage + 0.25 s_tone + 0.30 s_rel + 0.20 s_read] × (1 − p_safe) × (1 − p_dup)

借鉴 GitHub 开源方案 jev-chat/jev-chat-jarvis-ios 的「Shared 单一口径层 + 候选清洗排序 +
无需真机的口径回归」工程做法；本模块只做确定性文本特征计算，不调用模型、不引入第三方依赖。
"""
from __future__ import annotations

import re
from collections import Counter
from typing import Any

from models import ToneProfile

STAGE_LEXICON: dict[str, list[str]] = {
    "S1": ["你好", "认识", "嗨", "招呼", "慢慢聊", "怎么称呼", "第一次"],
    "S2": ["最近", "工作", "周末", "习惯", "分享", "聊聊", "回问", "安排", "节奏"],
    "S3": ["舒服", "惦记", "开心", "亲近", "默契", "慢慢来", "暖", "聊得来"],
    "S4": ["周末", "有空", "一起", "咖啡", "坐坐", "方便", "时间你定", "不着急"],
    "S5": ["确定关系", "在一起", "男朋友", "女朋友", "名分", "正式", "认真", "专属"],
    "S6": ["下班", "作息", "分担", "家务", "纪念日", "日常", "平淡", "一起过"],
    "S7": ["以后", "未来", "结婚", "规划", "长期", "长久", "打算", "过日子"],
    "S8": ["吵架", "生气", "误会", "抱歉", "对不起", "冷战", "不舒服", "边界", "委屈"],
    "S9": ["抱抱", "陪我", "累了", "难过", "心事", "信任", "安心", "脆弱"],
    "UNKNOWN": ["听明白", "聊聊", "想法", "随便", "在意"],
}

_STOP = set("的了吗呢啊呀吧哦嗯我也你他她它这那有是在不就都很挺一个一下什么怎么")


def _bigrams(text: str) -> set[str]:
    clean = re.sub(r"[^\u4e00-\u9fffA-Za-z0-9]", "", text).lower()
    return {clean[i:i + 2] for i in range(len(clean) - 1)}


def _jaccard(a: set[str], b: set[str]) -> float:
    if not a or not b:
        return 0.0
    return len(a & b) / len(a | b)


def _s_stage(text: str, stage: str) -> float:
    words = STAGE_LEXICON.get(stage, [])
    if not words:
        return 0.5
    hits = sum(1 for w in words if w in text)
    return min(1.0, hits / 2.0)


def _s_tone(text: str, tone: ToneProfile) -> float:
    score = 0.5
    if tone.warmth >= 0.6 and any(k in text for k in ("～", "舒服", "慢慢", "暖", "开心")):
        score += 0.2
    if tone.humor >= 0.6 and any(k in text for k in ("哈哈", "诶", "～", "轻松")):
        score += 0.15
    if tone.directness >= 0.6 and 12 <= len(text) <= 48:
        score += 0.1
    if tone.formality >= 0.6 and any(k in text for k in ("方便", "请", "您", "要不要")):
        score += 0.15
    return min(1.0, score)


def _s_rel(text: str, target_text: str) -> float:
    bg_c, bg_t = _bigrams(text), _bigrams(target_text)
    if not bg_t:
        return 0.5
    shared = bg_c & bg_t
    # 仅取非停用词二元组，避免虚词虚高
    meaningful = {g for g in shared if not any(ch in _STOP for ch in g)}
    return min(1.0, 0.35 + 0.65 * (len(meaningful) / max(1, min(len(bg_t), 8))))


def _s_read(text: str) -> float:
    n = len(text)
    if 12 <= n <= 60:
        return 1.0
    if n < 12:
        return max(0.2, n / 12.0)
    return max(0.2, 1.0 - (n - 60) / 100.0)


def score_candidate(text: str, target_text: str, stage: str, tone: ToneProfile,
                    p_safe: float = 0.0, p_dup: float = 0.0) -> float:
    base = (0.25 * _s_stage(text, stage) + 0.25 * _s_tone(text, tone)
            + 0.30 * _s_rel(text, target_text) + 0.20 * _s_read(text))
    return round(max(0.0, base * (1.0 - p_safe) * (1.0 - p_dup)), 4)


def rank_candidates(
    texts: list[str],
    styles: list[str],
    target_text: str,
    stage: str,
    tone: ToneProfile,
) -> tuple[list[str], list[str], list[float]]:
    """精确去重 + 近重复软惩罚 + 按 S(c) 降序；结果条数始终等于输入条数。"""
    scored: list[dict[str, Any]] = []
    seen_exact: set[str] = set()
    for i, text in enumerate(texts):
        if text in seen_exact:
            continue  # 精确重复直接丢弃
        seen_exact.add(text)
        p_dup = 0.0
        for prev in scored:
            sim = _jaccard(_bigrams(text), _bigrams(prev["text"]))
            if sim > 0.85:
                p_dup = max(p_dup, 0.9)
            elif sim > 0.60:
                p_dup = max(p_dup, 0.35)
        scored.append({
            "text": text,
            "style": styles[i] if i < len(styles) else "自然回应",
            "score": score_candidate(text, target_text, stage, tone, p_safe=0.0, p_dup=p_dup),
        })
    # 精确去重导致不足 count 时，仅把「被丢弃的重复项」低分（p_safe=1.0 → 0 分）补回末尾，
    # 既保证接口候选条数契约，又确保唯一候选始终排在前面。
    if len(scored) < len(texts):
        orig_counter = Counter(texts)
        kept_counter = Counter(x["text"] for x in scored)
        for text, cnt in orig_counter.items():
            missing = cnt - kept_counter.get(text, 0)
            for i, t in enumerate(texts):
                if missing <= 0:
                    break
                if t == text:
                    scored.append({"text": text, "style": styles[i] if i < len(styles) else "自然回应",
                                   "score": score_candidate(text, target_text, stage, tone, p_safe=1.0)})
                    missing -= 1
    scored.sort(key=lambda x: -x["score"])
    return ([x["text"] for x in scored], [x["style"] for x in scored],
            [x["score"] for x in scored])

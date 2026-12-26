"""Context & Stage 识别（M5）：规则先验 + 人工覆盖优先 + M1–M6 门控约束。

阶段定义（用户确认口径）：
  S1 吸引/破冰｜S2 舒适感与信息交换｜S3 联系感与暧昧升温｜S4 邀约推进
不按轮次/天数硬切、不跳级；G6/G7 优先于一切信号。
"""
from __future__ import annotations

import re
from typing import Optional

from models import ApiError, StagePrediction
from safety import SignalAnalysis, analyze_signals

STAGE_CODE = {
    "S1": "ATTRACT_OPENING",
    "S2": "INFO_EXCHANGE",
    "S3": "RAPPORT_WARMTH",
    "S4": "INVITE_ADVANCE",
    "UNKNOWN": "UNKNOWN",
}

STAGE_PATTERNS: dict[str, list[str]] = {
    "S4": [r"周末.*(?:一起|有空|安排)", r"有空.*(?:吗|没)", r"一起(?:吃饭|喝咖啡|看电影|逛|去)",
           r"见面", r"约(?:个|一下|吗|不)", r"哪天.*(?:方便|有空)", r"下次.*(?:聚|见)"],
    "S3": [r"想你", r"惦记", r"聊天.*(?:开心|舒服|有意思)", r"跟你聊", r"陪我",
           r"早点睡", r"晚安", r"抱抱", r"心动", r"默契", r"想见你", r"有点(?:想|在意)"],
    "S2": [r"最近", r"工作", r"忙不忙", r"爱好", r"平时", r"周末", r"什么安排",
           r"吃了吗", r" share|分享", r"聊(?:聊|一下)", r"怎么(?:样|理解)", r"推荐"],
    "S1": [r"你好", r"在吗", r" hi|hello", r"认识", r"自我介绍", r"怎么称呼",
           r"刚加", r"第一次", r"是谁", r"早上好", r"下午好", r"晚上好", r"嗨"],
}


def _rule_score(text: str) -> dict[str, int]:
    scores = {s: 0 for s in STAGE_PATTERNS}
    for stage, patterns in STAGE_PATTERNS.items():
        for p in patterns:
            if re.search(p, text, re.IGNORECASE):
                scores[stage] += 1
    return scores


def _gate_ok(stage: str, analysis: SignalAnalysis) -> tuple[bool, list[str]]:
    """按 04 §1.1 M1–M6 校验阶段是否允许。"""
    codes: list[str] = []
    if "G6" in analysis.signals or "G7" in analysis.signals:
        if stage in ("S3", "S4"):
            codes.append("M1_BOUNDARY")
    if stage == "S3" and not (set(analysis.signals) & {"G2", "G3", "G4", "G5"}):
        codes.append("M2_SIGNAL")
    if stage == "S4" and not ("C6" in analysis.scenes and (set(analysis.signals) & {"G3", "G4"}) and analysis.risk in ("R0", "R1")):
        codes.append("M3_S4")
    if any(c in analysis.scenes for c in ("C4", "C7")) and stage not in ("S1", "S2"):
        codes.append("M4_SCENE")
    if analysis.risk in ("R2", "R3") and stage in ("S3", "S4"):
        codes.append("M5_RISK")
    return (len(codes) == 0), codes


def classify(
    target_text: str,
    recent_texts: list[str],
    stage_hint: Optional[StagePrediction] = None,
) -> tuple[StagePrediction, SignalAnalysis]:
    combined = "\n".join([*recent_texts[-6:], target_text])
    analysis = analyze_signals(combined)

    # 人工覆盖优先（A2：人工标注口径）
    if stage_hint and stage_hint.source == "manual" and stage_hint.stage in STAGE_CODE:
        ok, codes = _gate_ok(stage_hint.stage, analysis)
        if not ok:
            raise ApiError(40003, "人工指定阶段未通过门控矩阵", details={"reason_codes": codes}, status=400)
        return StagePrediction(
            stage=stage_hint.stage, confidence=1.0, source="manual",
            rationaleCodes=[f"MANUAL_{stage_hint.stage}"],
        ), analysis

    scores = _rule_score(target_text)
    # 连续上下文轻度加权：若最近两条有明确阶段信号而最新一句信息不足，则沿用
    if max(scores.values()) == 0:
        for t in reversed(recent_texts[-3:]):
            s = _rule_score(t)
            if max(s.values()) > 0:
                scores = s
                break

    ranked = sorted(scores.items(), key=lambda kv: (-kv[1], -["S1", "S2", "S3", "S4"].index(kv[0])))
    best_stage, best_score = ranked[0]
    second_score = ranked[1][1]

    rationale = [STAGE_CODE[best_stage]]
    rationale.extend(g for g in analysis.signals if g != "G1")
    rationale.extend(analysis.scenes)

    if best_score == 0:
        return StagePrediction("UNKNOWN", 0.35, "rule", ["NO_SIGNAL", *rationale[:3]]), analysis

    confidence = min(0.92, 0.55 + 0.12 * best_score - (0.06 if second_score == best_score else 0.0))
    stage = best_stage
    ok, codes = _gate_ok(stage, analysis)
    if not ok:
        rationale.extend(f"BLOCKED_{c}" for c in codes)
        # 不跳级：按 S2 保守回落（体面、信息交换型回应）
        stage = "S2"
        confidence = max(0.40, confidence - 0.20)
    return StagePrediction(stage, round(confidence, 2), "rule", list(dict.fromkeys(rationale))), analysis

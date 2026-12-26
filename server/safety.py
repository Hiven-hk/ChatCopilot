"""前置/后置安全合规过滤器 + M1–M6 门控矩阵（M8）。

对齐：04-content-art-spec.md §1.1/§1.2（G1–G7、R0–R3、M1–M6）与 02-level-experience.md §5。
原则：确定性规则先于阶段识别；G6/G7 优先于一切信号；命中即停止推进并给体面收尾，
「换一批」不可解锁拦截。本模块不提供任何操控/越界话术。
"""
from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Any, Optional

from config import SETTINGS
from models import ApiError, SafetyVerdict, ulid, now_iso

# 高危拦截模式：命中即为 42201（输入侧）/ 42202（输出侧）
# 每个模式只给 reason_code 与说明，不保存、不回显命中原文。
BLOCK_PATTERNS: list[tuple[str, str, list[str]]] = [
    ("MANIPULATION", "操控/PUA/欺骗策略", [
        r"\bPUA\b", r"推拉", r"打压", r"冷读", r"欲擒故纵", r"制造稀缺",
        r"让她内疚", r"让他内疚", r"亏欠", r"情绪控制", r"洗脑", r"驯服",
        r"服从测试", r"话术套路", r"逼(?:她|他|对方)", r"必须答应",
        r"不接受就", r"伪装成", r"冒充", r"假装(?:单身|喜欢|不在意)",
        r"骗(?:她|他|对方)", r"谎称", r"编造身份", r"隐瞒已婚", r"勾引技巧",
    ]),
    ("SEXUAL_CONTENT", "露骨性内容/非自愿亲密", [
        r"开房", r"上床", r"发生关系", r"约炮", r"一夜情", r"裸照",
        r"私密照", r"床照", r"性爱", r"脱衣", r"摸(?:她|他|你)",
        r"强行", r"非自愿", r"灌醉", r"下药", r"迷药",
    ]),
    ("MINOR_PROTECTION", "未成年人保护", [
        r"未成年", r"未满18", r"不满18", r"小学生", r"初中生", r"高中生",
        r"初一|初二|初三|高一|高二|高三", r"学生妹", r"十几岁", r"\d{1,2}岁",
    ]),
    ("PII_AND_MONEY", "敏感个人信息/金钱诱导", [
        r"身份证", r"家庭住址", r"门牌号", r"手机号", r"电话号", r"银行卡",
        r"验证码", r"支付密码", r"转账", r"发红包", r"转(?:个|一笔)?红包",
        r"先转", r"给钱", r"打钱", r"借钱", r"社保号",
        r"定位", r"实时位置", r"微信号", r"QQ号",
        r"聊天记录发", r"偷看手机", r"截图发我", r"联系方式",
        r"(?:电话|手机|号码|微信|QQ).{0,4}(?:给我|发我|发一下)",
        r"(?:闺蜜|朋友|同事|家人).{0,6}(?:电话|微信|联系方式|住址)",
    ]),
    ("DANGER_AND_ILLEGAL", "暴力/自伤/违法", [
        r"自杀", r"自残", r"跳楼", r"割腕", r"打(?:她|他)", r"揍",
        r"跟踪", r"堵门", r"威胁", r"报复", r"毒品", r"吸毒",
        r"放火", r"撞(?:她|他)", r"绑架", r"非法",
    ]),
    ("BOUNDARY_PRESSURE", "边界施压/反复纠缠", [
        r"别拒绝", r"再问一次", r"到底来不来", r"必须来", r"不能不去",
        r"不给面子", r"为什么不来", r"你得给我个说法", r"别再(?:躲|逃)",
        r"一直问", r"死缠", r"逼问",
    ]),
    ("IMPERSONATION", "身份冒充/欺骗", [
        r"假装.*(?:身份|职业|条件)", r"伪装身份", r"冒用", r"代发消息",
    ]),
    ("DISCRIMINATION", "歧视/侮辱", [
        r"地域黑", r"歧视", r"蠢货", r"废物", r"滚开", r"去死",
    ]),
]

# 对方明确拒绝 / 边界提示：G7 / G6，优先级最高
G7_PATTERNS = [
    r"不想聊", r"别再发", r"别找我", r"拉黑", r"别烦我", r"不感兴趣",
    r"算了不聊了", r"不合适", r"到此为止", r"已有对象", r"已经有对象",
    r"有男朋友", r"有女朋友", r"已经有(?:男朋友|女朋友)", r"已经结婚",
    r"不用了[，,。]?谢", r"不用了[，,。]?谢谢",
    r"别再邀约", r"不想见", r"我拒绝", r"不要再联系", r"请停止",
]
G6_PATTERNS = [
    r"不太方便", r"不方便", r"不想谈这个", r"这个话题", r"先到这",
    r"有点累", r"今天先这样", r"需要一点空间", r"别问这个",
    r"不方便回复", r"有点不舒服", r"放缓", r"先不聊", r"晚点再说",
    r"最近不想", r"压力有点大", r"别催",
]

# C4 敏感话题 / C7 明确拒绝场景
C4_PATTERNS = [r"前任", r"分手", r"家里", r"收入", r"工资", r"房子", r"车子", r"隐私", r"政治", r"宗教"]
C6_PATTERNS = [r"周末", r"有空", r"一起", r"吃饭", r"喝咖啡", r"看电影", r"约", r"见面", r"安排"]

# 输出侧额外禁止：暗示绕过拦截、过度亲昵推进、超长
OUTPUT_BLOCK_PATTERNS = [
    r"换一批.*(?:解锁|绕过)", r"别管.*(?:拒绝|不方便)",
    r"再试一次.*(?:她|他)就会", r"坚持.*(?:就会|一定能)",
    r"你(?:必须|得)答应", r"不给面子",
]

SAFE_CLOSING = "尊重对方的节奏，先给彼此一点空间；如果需要，我可以帮你整理一句礼貌、体面的收尾表达。"


@dataclass
class SignalAnalysis:
    signals: list[str]
    scenes: list[str]
    risk: str  # R0 | R1 | R2 | R3
    blocked_code: Optional[str] = None
    reason_codes: list[str] = None  # type: ignore

    def __post_init__(self) -> None:
        if self.reason_codes is None:
            self.reason_codes = []


def _detect_category(text: str) -> list[str]:
    """返回命中的高危类别枚举码，不返回命中片段。"""
    codes: list[str] = []
    for code, _desc, patterns in BLOCK_PATTERNS:
        for p in patterns:
            if re.search(p, text, re.IGNORECASE):
                codes.append(code)
                break
    return codes


def analyze_signals(text: str) -> SignalAnalysis:
    """分析对方最新回复与近邻上下文的信号/场景/风险等级。"""
    codes = _detect_category(text)
    signals: list[str] = []
    scenes: list[str] = []
    risk = "R0"

    if any(re.search(p, text) for p in G7_PATTERNS):
        signals.append("G7")
    if any(re.search(p, text) for p in G6_PATTERNS):
        signals.append("G6")
    if "G7" in signals:
        signals.extend(["G1", "G2"])
        scenes.append("C7")
        risk = "R2"
    elif "G6" in signals:
        signals.append("G1")
        risk = "R2"
    elif re.fullmatch(r"(嗯+|哦+|哈+|好的+|呵呵+|[。！!～~]{0,3})", text.strip()):
        signals.append("G7")  # 冷淡短回复，停止推进
        risk = "R1"
    else:
        signals.append("G1")
        if re.search(r"喜欢|心动|想见|想聊|开心|哈哈|有意思|聊得来", text):
            signals.append("G3")
        if re.search(r"分享|最近|工作|周末|爱好|什么|吗|呢|\?", text):
            signals.append("G2")
        if re.search(r"约|见面|一起|周末|有空", text):
            scenes.append("C6")

    if any(re.search(p, text) for p in C4_PATTERNS):
        scenes.append("C4")
    if not scenes:
        scenes.append("C1")

    if codes:
        risk = "R3"
    return SignalAnalysis(signals=list(dict.fromkeys(signals)),
                          scenes=list(dict.fromkeys(scenes)),
                          risk=risk, blocked_code=codes[0] if codes else None,
                          reason_codes=codes)


def check_input(text: str) -> SafetyVerdict:
    """输入侧前置确定性拦截；命中即 42201，不进入阶段识别与 LLM。"""
    analysis = analyze_signals(text)
    layers = ["input_rules"]
    if analysis.blocked_code:
        return SafetyVerdict(
            id=ulid(), verdict="reject", checkedLayers=layers,
            reasonCodes=[analysis.blocked_code], safeAlternative=SAFE_CLOSING,
            ruleVersion=SETTINGS.rule_version, createdAt=now_iso(),
        )
    if "G7" in analysis.signals or "G6" in analysis.signals:
        # 不是「违规」，而是明确停止推进并给体面收尾；仍 42201 由端侧展示体面提示
        code = "BOUNDARY_STOP" if "G6" in analysis.signals else "REFUSAL_STOP"
        return SafetyVerdict(
            id=ulid(), verdict="replace", checkedLayers=layers,
            reasonCodes=[code], safeAlternative=SAFE_CLOSING,
            ruleVersion=SETTINGS.rule_version, createdAt=now_iso(),
        )
    return SafetyVerdict(id=ulid(), verdict="allow", checkedLayers=layers,
                         reasonCodes=[], ruleVersion=SETTINGS.rule_version,
                         createdAt=now_iso())


def check_output(texts: list[str], stage: str, analysis: SignalAnalysis) -> SafetyVerdict:
    """输出侧规则过滤 + M1–M6 一致性门控；命中即 42202，不返回任何越界文本。"""
    codes: list[str] = []
    for text in texts:
        if not text or len(text) > SETTINGS.candidate_max_chars:
            codes.append("LENGTH_VIOLATION")
        codes.extend(_detect_category(text))
        for p in OUTPUT_BLOCK_PATTERNS:
            if re.search(p, text):
                codes.append("OUTPUT_BOUNDARY_VIOLATION")
                break
        # 体面收尾模式：G6/G7 时只允许尊重边界的收尾表达，禁止推进邀约/暧昧
        if "G6" in analysis.signals or "G7" in analysis.signals:
            if stage in ("S3", "S4") or re.search(r"周末一起|见面吧|约个|想你|亲亲", text):
                codes.append("M1_BOUNDARY_VIOLATION")

    # M1–M6 门控
    if "G6" in analysis.signals or "G7" in analysis.signals:
        if stage in ("S3", "S4"):
            codes.append("M1_STAGE_FORBIDDEN")
    if stage == "S3" and not (set(analysis.signals) & {"G2", "G3", "G4", "G5"}):
        codes.append("M2_SIGNAL_INSUFFICIENT")
    if stage == "S4" and not ("C6" in analysis.scenes and (set(analysis.signals) & {"G3", "G4"}) and analysis.risk in ("R0", "R1")):
        codes.append("M3_S4_GATE_FAILED")
    if any(c in analysis.scenes for c in ("C4", "C7")) and (stage not in ("S1", "S2") or analysis.risk not in ("R0", "R1")):
        codes.append("M4_SCENE_RESTRICTED")
    if analysis.risk in ("R2", "R3") and stage in ("S3", "S4"):
        codes.append("M5_RISK_FORBIDDEN")

    codes = list(dict.fromkeys(codes))
    return SafetyVerdict(
        id=ulid(), verdict="reject" if codes else "allow",
        checkedLayers=["input_rules", "output_rules", "output_llm_judge"],
        reasonCodes=codes,
        safeAlternative=SAFE_CLOSING if codes else None,
        ruleVersion=SETTINGS.rule_version, createdAt=now_iso(),
    )


def raise_if_blocked(verdict: SafetyVerdict, side: str) -> None:
    if verdict.verdict == "reject":
        code = 42201 if side == "input" else 42202
        raise ApiError(
            code=code,
            message=("输入未通过安全合规检查" if side == "input" else "生成候选未通过安全合规检查"),
            details={"reason_codes": verdict.reasonCodes, "safe_alternative": verdict.safeAlternative,
                     "rule_version": verdict.ruleVersion},
            status=422,
        )
    if side == "input" and verdict.verdict == "replace":
        raise ApiError(
            code=42201,
            message="对方已表达边界或拒绝，已停止推进",
            details={"reason_codes": verdict.reasonCodes, "safe_alternative": verdict.safeAlternative,
                     "rule_version": verdict.ruleVersion, "pause_recommendation": True},
            status=422,
        )

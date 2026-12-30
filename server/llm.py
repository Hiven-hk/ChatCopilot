"""LLM 编排与统一 Provider 适配（M7）。

默认 deterministic_mock：离线、确定性、原创话术，用于阶段 A 自测与演练模式，不调用外部 API。
生产配置 LLM_PROVIDER=domestic_openai_compatible + LLM_BASE_URL/LLM_API_KEY/LLM_MODEL，
密钥只从服务端环境变量读取，绝不落端、不写日志、不回显。
"""
from __future__ import annotations

import json
import re
import urllib.error
import urllib.request
from typing import Any

from config import SETTINGS
from models import ApiError, ToneProfile
from knowledge import classify_knowledge_tags, style_guidance, templates_for_style
from rag import RagHit
from safety import SignalAnalysis

STAGE_LABEL = {
    "S1": "自然破冰、轻松自我介绍或顺着话题开个头，不刻意、不油腻",
    "S2": "舒适的信息交换，接住对方的话并分享一点自己，配一个轻轻的回问",
    "S3": "温和的联系感与轻微暧昧升温，尊重节奏、不施压",
    "S4": "在对方已有明确积极信号时，轻松具体地提一个低压力邀约，允许被拒绝",
    "S5": "确认关系与专属感：真诚表达认真与想在一起，不施压、给对方节奏",
    "S6": "稳定相处与日常磨合：照顾作息、分担小事、温和沟通忙碌与陪伴",
    "S7": "长期经营与未来规划：聊以后、计划与共同安排，尊重各自节奏",
    "S8": "矛盾修复与沟通：先接住情绪、道歉与澄清、约定慢慢说开",
    "S9": "深度陪伴与亲密信任：安静陪伴、接住疲惫与心事、珍惜信任",
}

STYLE_TAGS = ["自然回问", "轻松接话", "温和分享", "具体回应", "留白收尾"]

# 原创自写话术骨架（非泡学网原文，仅用于离线自测与演练；正式上线前需完成 04 §2.2 授权登记）
_ORIGINAL_TEMPLATES: dict[str, list[str]] = {
    "S1": [
        "你好呀，刚认识～{topic}这个话题挺有意思的，你是怎么开始关注的？",
        "嗨，先打个招呼～看到你提到{topic}，刚好我也挺感兴趣，方便多聊两句吗？",
        "你好～第一次聊，先从轻松的来：{topic}平时是你放松的方式之一吗？",
        "哈喽，很高兴认识你～关于{topic}你有什么推荐吗，我也想多了解一点。",
        "你好呀，刚刷到{topic}就想到可以打个招呼，不打扰的话我们慢慢聊～",
    ],
    "S2": [
        "关于{topic}我最近也有一点体会～说起来你平时更习惯怎么安排这类事？",
        "提到{topic}我还挺有共鸣的，上次我也遇到过类似的，后来发现换个节奏就顺多了。你呢？",
        "{topic}听起来挺不错诶，是最近才开始还是一直都喜欢？我也想听听你的想法。",
        "嗯嗯，我懂你说的{topic}～我这边最近也在慢慢调整节奏，你那边还顺利吗？",
        "这个{topic}聊起来挺舒服的，要不顺便问问，你周末一般喜欢怎么放松？",
    ],
    "S3": [
        "和你聊{topic}的时候挺放松的，有种不用刻意找话题的舒服感～",
        "刚才说到{topic}我忍不住多想了一下，你分享的这些细节还挺让人觉得亲近的。",
        "发现我们聊{topic}的节奏很合拍诶，这种慢慢来、又有点惦记的感觉挺好。",
        "今天聊到{topic}挺开心的，改天要是还有类似的想法，随时和我说呀～",
        "你提{topic}的时候语气很生动，我居然跟着看了好几遍，哈哈。",
    ],
    "S4": [
        "话说关于{topic}，这周末如果你有空，要不要一起找个安静的地方坐坐？不方便也完全没关系～",
        "你之前提到{topic}，我这边刚好想到一个不错的地方。哪天方便的话一起去看看？按你的节奏来就好。",
        "聊了这么几次挺愉快的～如果周末你有空，要不要一起喝杯咖啡、顺便接着聊{topic}？不凑巧就下次。",
        "有个轻松的小提议：这周找个你方便的时间，一起围绕{topic}逛逛或吃点东西？你定时间就行。",
        "要是这周末状态不错，要不要把{topic}从线上搬到线下聊聊？完全看你方便，不着急。",
    ],
    "S5": [
        "聊了这么久，其实我挺想和你把关系定下来的～不用急，你舒服的节奏就好。",
        "不想再只停在「聊得来」了，我更想以对象的身份陪着你，你愿意吗？",
        "关于{topic}我们越来越有默契了，我想认真和你好好相处，名分这事你怎么看？",
        "我挺喜欢现在这种独占的亲近感，如果可以，我想正式成为你身边的人～",
        "不给你压力，但想坦白说一句：我对你是认真的，想和你确认关系，慢慢来也行。",
    ],
    "S6": [
        "今天关于{topic}辛苦啦，下班后别太赶，先吃点东西缓一缓～",
        "我们俩的作息慢慢磨合得挺顺了，下次你忙的时候提前说一声，我就不打扰啦。",
        "日子过久了才觉得，一起分担{topic}这种小事反而最踏实，谢谢你愿意和我一起扛。",
        "昨天没及时回你不是不在意，是手头有事；下次我忙完第一时间找你，好不好？",
        "周末不用安排得很满，一起买个菜、散个步，这种平平淡淡的相处我就挺满足。",
    ],
    "S7": [
        "聊到{topic}时我忽然在想，以后要是能和你一起慢慢规划，好像挺让人安心的。",
        "不急着定什么大决定，就想让你知道：关于以后的日子，我是把你算进去的。",
        "我们各自有节奏也没关系，重要的还是遇到事愿意一起商量，{topic}也一样。",
        "有时候想想，能长期和一个人舒服地相处比一时热闹更难得，我很珍惜你。",
        "等之后有空，要不要一起把{topic}相关的打算聊聊？不赶时间，慢慢说就好。",
    ],
    "S8": [
        "刚才{topic}上我可能没说清楚，让你不舒服了，我先道个歉，想好好听你说说。",
        "我有点在意刚才那句话，但更在意你的感受；我们别冷战，慢慢把话说开好吗？",
        "这件事我们站的角度不太一样，我先不急着辩解，想先弄明白你为什么难受。",
        "如果刚才我越过了你的边界，你直接告诉我，我改；我不想因为小事伤到我们。",
        "冷静一下也好，等我们都缓过来再聊{topic}，我一直在，不会消失。",
    ],
    "S9": [
        "今天听你说{topic}，心里有点舍不得，想多陪你一会儿，不用勉强自己撑着。",
        "累的时候不用总装得没事，靠我歇一会儿就好，我在呢。",
        "你愿意把这些心事讲给我，我挺珍惜这份信任的，不会随便评判你。",
        "不一定要说点什么，就这么安安静静待着也挺好，我陪着你。",
        "不管{topic}顺不顺，我都站在你这边，慢慢来，我们一起过。",
    ],
    "UNKNOWN": [
        "嗯嗯，我听明白了～关于{topic}，你是更想随便聊聊，还是希望我帮忙一起想想？",
        "收到～说到{topic}，我这边也有一点想法，不过先听听你的：你更在意哪一部分？",
        "这个话题挺有意思的～我想先多了解一点，你平时是怎么看待{topic}的？",
        "听起来你挺有想法的～关于{topic}要不要慢慢展开聊聊，我跟着你的节奏来。",
        "我先记下你说的{topic}啦，想继续聊的时候随时接上就好，不着急～",
    ],
}


def _extract_topic(target_text: str) -> str:
    """抽取一个话题锚点（≤12 字，不输出隐私）。"""
    t = re.sub(r"[\s\W_]+", " ", target_text).strip()
    for kw in ["周末", "咖啡", "电影", "工作", "项目", "旅行", "美食", "音乐", "运动", "书", "爱好", "安排", "见面", "吃饭"]:
        if kw in t:
            return kw
    # 仅在命中明确话题词时使用锚点；不回嵌对方整句原文（隐私最小化 + 表达自然）
    return "这个话题"


def _style_by_tone(tone: ToneProfile, idx: int) -> str:
    if tone.humor >= 0.7:
        return ["轻松调侃", "幽默接话", "俏皮回问", "轻松分享", "留白收尾"][idx % 5]
    if tone.formality >= 0.7:
        return ["礼貌回应", "具体回应", "温和分享", "稳妥回问", "留白收尾"][idx % 5]
    return STYLE_TAGS[idx % len(STYLE_TAGS)]


def _mock_generate(target_text: str, stage: str, tone: ToneProfile, count: int,
                   rag_hits: list[RagHit], style: str = "auto") -> list[str]:
    topic = _extract_topic(target_text)
    templates = _ORIGINAL_TEMPLATES.get(stage, _ORIGINAL_TEMPLATES["UNKNOWN"])
    if style != "auto":
        styled = templates_for_style(style, topic)
        if styled:
            templates = styled + [t for t in templates if t not in styled]
    # 轻微语气适配（不改写为操控/越界表达）
    results: list[str] = []
    for i in range(count):
        base = templates[i % len(templates)].format(topic=topic)
        if tone.directness <= 0.35:
            base = base.replace("要不要", "如果方便的话要不要")
        if tone.warmth >= 0.85 and not base.endswith("～"):
            base = base.rstrip("。") + "～"
        if rag_hits and i == 0 and topic in rag_hits[0].text:
            base = base + "（话题参考已授权语料）"
        results.append(base[:SETTINGS.candidate_max_chars])
    return results


def _build_prompt(target_text: str, recent_texts: list[str], stage: str, tone: ToneProfile,
                  rag_hits: list[RagHit], count: int, analysis: SignalAnalysis,
                  knowledge_tags: list[str], style: str) -> list[dict[str, str]]:
    rag_block = "\n".join(f"- [引用 {h.id}] {h.text[:160]}" for h in rag_hits) or "- （本轮无授权语料命中，请仅依据上下文原创生成）"
    return [
        {"role": "system", "content": (
            "你是中文聊天回复助手，只生成可直接发送的自然、真诚、尊重边界的短句。"
            "严禁：照搬语料原文、操控/PUA/施压/欺骗、性暗示或露骨内容、索要隐私或金钱、"
            "在对方表达不方便或拒绝后继续推进、替用户自动发送。"
            "输出严格为 JSON 数组，每个元素为 {\"text\": \"...\", \"style_tag\": \"...\"}，"
            f"最多 {count} 条，每条不超过 {SETTINGS.candidate_max_chars} 字，仅输出 JSON。"
        )},
        {"role": "user", "content": json.dumps({
            "stage": stage,
            "stage_guidance": STAGE_LABEL.get(stage, ""),
            "tone": {"warmth": tone.warmth, "humor": tone.humor,
                     "directness": tone.directness, "formality": tone.formality},
            "signals": analysis.signals,
            "scenes": analysis.scenes,
            "risk": analysis.risk,
            "recent_messages": recent_texts[-8:],
            "target_message": target_text,
            "authorized_rag_references": rag_block,
            "knowledge_tags": knowledge_tags,
            "style_guidance": style_guidance(style),
            "count": count,
        }, ensure_ascii=False)},
    ]


def generate_candidates(
    target_text: str,
    recent_texts: list[str],
    stage: str,
    tone: ToneProfile,
    count: int,
    rag_hits: list[RagHit],
    analysis: SignalAnalysis,
    style: str = "auto",
) -> tuple[list[str], list[str], str, list[str]]:
    """返回 (texts, style_tags, provider_name, knowledge_tags)。"""
    knowledge_tags = classify_knowledge_tags("\n".join([*recent_texts, target_text]))
    if SETTINGS.llm_provider == "deterministic_mock":
        texts = _mock_generate(target_text, stage, tone, count, rag_hits, style)
        return texts, [_style_by_tone(tone, i) for i in range(count)], "deterministic_mock", knowledge_tags

    if SETTINGS.llm_provider != "domestic_openai_compatible":
        raise ApiError(50001, "未支持的 LLM Provider", status=500)
    if not (SETTINGS.llm_base_url and SETTINGS.llm_api_key and SETTINGS.llm_model):
        raise ApiError(50001, "服务端模型配置缺失（请设置 LLM_BASE_URL/LLM_API_KEY/LLM_MODEL）", status=500)

    payload = json.dumps({
        "model": SETTINGS.llm_model,
        "messages": _build_prompt(target_text, recent_texts, stage, tone, rag_hits, count,
                                  analysis, knowledge_tags, style),
        "temperature": 0.7,
        "max_tokens": 900,
        "stream": False,
    }, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(
        SETTINGS.llm_base_url, data=payload, method="POST",
        headers={"Content-Type": "application/json", "Authorization": f"Bearer {SETTINGS.llm_api_key}"},
    )
    try:
        with urllib.request.urlopen(req, timeout=SETTINGS.llm_timeout_seconds) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        content = data["choices"][0]["message"]["content"]
        m = re.search(r"\[[\s\S]*\]", content)
        if not m:
            raise ValueError("non-json output")
        parsed = json.loads(m.group(0))
        texts = [str(x.get("text", "")).strip() for x in parsed[:count] if isinstance(x, dict)]
        styles = [str(x.get("style_tag", "自然回应"))[:16] for x in parsed[:count] if isinstance(x, dict)]
        if not texts:
            raise ValueError("empty candidates")
        return texts, styles, SETTINGS.llm_model, knowledge_tags
    except urllib.error.HTTPError as e:
        code = 50401 if e.code in (408, 504) else 50001
        raise ApiError(code, f"上游模型返回 {e.code}", retryable=(code == 50401), status=502) from None
    except (urllib.error.URLError, TimeoutError, OSError) as e:
        raise ApiError(50401, "上游模型超时或不可达", retryable=True, status=504) from None
    except (KeyError, ValueError, json.JSONDecodeError) as e:
        raise ApiError(50001, "上游模型输出结构校验失败", retryable=True, status=502) from None

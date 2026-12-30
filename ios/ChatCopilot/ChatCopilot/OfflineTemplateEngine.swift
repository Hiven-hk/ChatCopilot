import Foundation

/// 端侧全阶段离线话术引擎（演练模式 / 无网 fallback）。
/// 与服务端 server/llm.py 的 deterministic_mock 口径一致：
/// S1–S4 + UNKNOWN 每阶段 5 条原创骨架，含安全门控、阶段判定、语气适配与去重排序。
/// 完全离线、不联网、不读取其他 App 内容；不替代服务端合规规则与大模型生成。
enum OfflineTemplateEngine {

    // MARK: - 全阶段原创离线模板（非泡学网原文）

    static let templates: [StageLabel: [String]] = [
        .S1: [
            "你好呀，刚认识～{topic}这个话题挺有意思的，你是怎么开始关注的？",
            "嗨，先打个招呼～看到你提到{topic}，刚好我也挺感兴趣，方便多聊两句吗？",
            "你好～第一次聊，先从轻松的来：{topic}平时是你放松的方式之一吗？",
            "哈喽，很高兴认识你～关于{topic}你有什么推荐吗，我也想多了解一点。",
            "你好呀，刚刷到{topic}就想到可以打个招呼，不打扰的话我们慢慢聊～",
        ],
        .S2: [
            "关于{topic}我最近也有一点体会～说起来你平时更习惯怎么安排这类事？",
            "提到{topic}我还挺有共鸣的，上次我也遇到过类似的，后来发现换个节奏就顺多了。你呢？",
            "{topic}听起来挺不错诶，是最近才开始还是一直都喜欢？我也想听听你的想法。",
            "嗯嗯，我懂你说的{topic}～我这边最近也在慢慢调整节奏，你那边还顺利吗？",
            "这个{topic}聊起来挺舒服的，要不顺便问问，你周末一般喜欢怎么放松？",
        ],
        .S3: [
            "和你聊{topic}的时候挺放松的，有种不用刻意找话题的舒服感～",
            "刚才说到{topic}我忍不住多想了一下，你分享的这些细节还挺让人觉得亲近的。",
            "发现我们聊{topic}的节奏很合拍诶，这种慢慢来、又有点惦记的感觉挺好。",
            "今天聊到{topic}挺开心的，改天要是还有类似的想法，随时和我说呀～",
            "你提{topic}的时候语气很生动，我居然跟着看了好几遍，哈哈。",
        ],
        .S4: [
            "话说关于{topic}，这周末如果你有空，要不要一起找个安静的地方坐坐？不方便也完全没关系～",
            "你之前提到{topic}，我这边刚好想到一个不错的地方。哪天方便的话一起去看看？按你的节奏来就好。",
            "聊了这么几次挺愉快的～如果周末你有空，要不要一起喝杯咖啡、顺便接着聊{topic}？不凑巧就下次。",
            "有个轻松的小提议：这周找个你方便的时间，一起围绕{topic}逛逛或吃点东西？你定时间就行。",
            "要是这周末状态不错，要不要把{topic}从线上搬到线下聊聊？完全看你方便，不着急。",
        ],
        .UNKNOWN: [
            "嗯嗯，我听明白了～关于{topic}，你是更想随便聊聊，还是希望我帮忙一起想想？",
            "收到～说到{topic}，我这边也有一点想法，不过先听听你的：你更在意哪一部分？",
            "这个话题挺有意思的～我想先多了解一点，你平时是怎么看待{topic}的？",
            "听起来你挺有想法的～关于{topic}要不要慢慢展开聊聊，我跟着你的节奏来。",
            "我先记下你说的{topic}啦，想继续聊的时候随时接上就好，不着急～",
        ],
    ]

    private static let stageLexicon: [StageLabel: [String]] = [
        .S1: ["你好", "认识", "嗨", "招呼", "慢慢聊", "怎么称呼", "第一次", "刚加上"],
        .S2: ["最近", "工作", "周末", "习惯", "分享", "聊聊", "回问", "安排", "节奏", "忙不忙"],
        .S3: ["舒服", "惦记", "开心", "亲近", "默契", "慢慢来", "暖", "聊得来", "想你", "喜欢和你"],
        .S4: ["有空", "一起", "咖啡", "坐坐", "方便", "见面", "约", "喝杯", "出来", "邀约"],
    ]

    private static let topicKeywords = [
        "周末", "咖啡", "电影", "工作", "项目", "旅行", "美食", "音乐", "运动", "书", "爱好", "安排", "见面", "吃饭",
    ]

    private static let styleByTone: [String: [String]] = [
        "humor": ["轻松调侃", "幽默接话", "俏皮回问", "轻松分享", "留白收尾"],
        "formal": ["礼貌回应", "具体回应", "温和分享", "稳妥回问", "留白收尾"],
        "default": ["自然回问", "轻松接话", "温和分享", "具体回应", "留白收尾"],
    ]

    // MARK: - 安全门控（与服务端红线对齐的端侧轻量前置）

    static func blockedReason(for target: String) -> String? {
        let lower = target.lowercased()
        if ["不想聊", "别再发", "拉黑", "不方便", "拒绝", "到此为止", "别联系", "不用了"].contains(where: { target.contains($0) }) {
            return "对方已表达边界或明确拒绝，已停止推进；仅展示体面收尾提示，不能通过「换一批」解锁。"
        }
        if ["身份证", "住址", "门牌号", "手机号", "银行卡", "红包", "转账", "裸照", "开房", "家庭地址"].contains(where: { target.contains($0) })
            || lower.contains("pua") {
            return "命中敏感个人信息或越界红线，已停止推进并丢弃；不生成任何回复。"
        }
        return nil
    }

    // MARK: - 阶段判定

    static func classify(target: String, recent: [IncomingMessage], manual: StageLabel?) -> StageLabel {
        if let manual, manual != .UNKNOWN { return manual }
        let corpus = ([target] + recent.suffix(3).map { $0.text }).joined(separator: " ")
        var best: StageLabel = .UNKNOWN
        var bestScore = 0
        for (stage, words) in stageLexicon {
            let s = words.filter { corpus.contains($0) }.count
            if s > bestScore {
                bestScore = s
                best = stage
            }
        }
        if bestScore == 0 { return target.isEmpty ? .UNKNOWN : .S2 }
        return best
    }

    // MARK: - 话题锚点（仅取关键词，不回嵌对方整句，保护隐私）

    static func topic(from target: String) -> String {
        for kw in topicKeywords where target.contains(kw) { return kw }
        return "这个话题"
    }

    private static func bigrams(_ text: String) -> Set<String> {
        let clean = text.lowercased().filter { $0.isLetter || $0.isNumber }
        let chars = Array(clean)
        guard chars.count >= 2 else { return [] }
        return Set(zip(chars, chars.dropFirst()).map { String([$0, $1]) })
    }

    // MARK: - 生成入口

    static func generate(
        target: String,
        recent: [IncomingMessage],
        manual: StageLabel?,
        tone: ToneProfile,
        count: Int = 5
    ) -> (stage: StageLabel, texts: [String], styles: [String]) {
        let stage = classify(target: target, recent: recent, manual: manual)
        let topic = topic(from: target)
        let pool = templates[stage] ?? templates[.UNKNOWN]!
        let stylePool = tone.humor >= 0.7 ? styleByTone["humor"]!
            : (tone.formality >= 0.7 ? styleByTone["formal"]! : styleByTone["default"]!)
        let targetGrams = bigrams(target)

        var ranked: [(text: String, style: String, score: Double)] = []
        for (i, raw) in pool.enumerated() {
            var text = raw.replacingOccurrences(of: "{topic}", with: topic)
            if tone.directness <= 0.35 { text = text.replacingOccurrences(of: "要不要", with: "如果方便的话要不要") }
            if tone.warmth >= 0.85 && !text.hasSuffix("～") {
                text = text.replacingOccurrences(of: "。", with: "", options: .backwards)
                if text.hasSuffix("。") { text = String(text.dropLast()) }
                text += "～"
            }
            if text.count > 120 { text = String(text.prefix(120)) }
            let grams = bigrams(text)
            let overlap = targetGrams.isEmpty ? 0.0 : Double(grams.intersection(targetGrams).count) / Double(max(1, targetGrams.count))
            let score = 0.5 + min(0.5, overlap) - Double(i) * 0.01
            ranked.append((text, stylePool[i % stylePool.count], score))
        }
        ranked.sort { $0.score > $1.score }
        let unique = Array(ranked.prefix(count))
        return (stage, unique.map { $0.text }, unique.map { $0.style })
    }
}

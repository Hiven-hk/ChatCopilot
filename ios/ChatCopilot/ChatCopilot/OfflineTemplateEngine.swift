import Foundation

/// 端侧全阶段离线话术引擎（演练模式 / 无网 fallback）。
/// 与服务端 server/llm.py 的 deterministic_mock 口径一致：
/// S1–S9 + UNKNOWN 每阶段 5 条原创骨架，另含冷读术/M3/温和推拉/稳定陪伴 5 类风格池，
/// 含安全门控、阶段判定、语气适配与去重排序；默认输出 5 条候选。
/// 完全离线、不联网、不读取其他 App 内容；不替代服务端合规规则与大模型生成。
enum OfflineTemplateEngine {

    /// 话术体系风格（迷男 M3 / 冷读术 / 温和推拉 / 稳定陪伴）
    enum ReplyStyle: String, CaseIterable {
        case auto = "auto"
        case coldRead = "cold_read"
        case m3Attract = "m3_attract"
        case m3Comfort = "m3_comfort"
        case pushPullSoft = "push_pull_soft"
        case dailyCompanion = "daily_companion"

        var displayName: String {
            switch self {
            case .auto: return "自动"
            case .coldRead: return "冷读术"
            case .m3Attract: return "M3 吸引"
            case .m3Comfort: return "M3 舒适感"
            case .pushPullSoft: return "温和推拉"
            case .dailyCompanion: return "稳定陪伴"
            }
        }
    }

    /// 冷读 / M3 / 泡学常见语境的原创健康话术池（不含操控、打压与露骨内容）
    static let styleTemplates: [ReplyStyle: [String]] = [
        .coldRead: [
            "感觉你平时挺会照顾别人情绪的，但自己累了反倒习惯先扛着～我猜得准不准？",
            "跟你聊{topic}的时候觉得，你不是那种随便附和的人，心里其实有自己的一套标准。",
            "我有点猜你对外比较松弛、但对真正在意的事还挺认真的，是这样吗？",
            "你说话总留一点余地，像是习惯先观察再决定要不要敞开心，我理解得对不对？",
            "感觉你挺喜欢那种不用刻意热闹、但相处起来很自在的关系，{topic}应该也是吧？",
            "我猜你忙起来会把情绪往后放，等闲下来才慢慢回过神，会不会中？",
            "你提到{topic}的语气挺轻松的，但好像背后还藏着点自己的小坚持，愿意说说吗？",
            "像是表面随和、其实对边界挺清楚的人，这点我还挺欣赏的，猜错你纠正我呀～",
            "我总觉得你更在意「聊得舒服」而不是聊得多热闹，{topic}上是不是也这样？",
            "感觉你不太爱把话说满，留三分给自己，这种分寸感挺难得的，我猜得靠谱吗？",
        ],
        .m3Attract: [
            "先不急着聊太深～关于{topic}，你第一反应会想到什么？我挺好奇的。",
            "刚认识就聊{topic}其实挺有意思，感觉你身上有种不急着证明什么的自在。",
            "我注意到你讲{topic}时挺有画面感的，换个角度说说看？",
            "不按套路来反而轻松：关于{topic}，我想听你自己的版本～",
            "先打个招呼～{topic}这个点挺抓人的，我们慢慢聊就好。",
        ],
        .m3Comfort: [
            "聊到{topic}我发现我们节奏很像，都是先把话说舒服了再往前走的人。",
            "这种不用抢话、也不用硬找话题的相处挺难得的，{topic}就这么慢慢聊吧。",
            "你说的{topic}让我想到点自己的经历，回头细讲；先听听你那边后来怎么了？",
            "跟对面这个人聊久了会自然放松下来，大概就是现在这种感觉～",
            "把{topic}摊开聊聊挺好的，不用急着下结论，我都在听。",
        ],
        .pushPullSoft: [
            "关于{topic}我可能得先保留一点好奇心，等你多说两句再下结论～",
            "哈哈你这个说法有点意思，我一半赞同、一半还想再听听你怎么圆。",
            "先不急着夸你，{topic}上我更想看你怎么想，别让我太容易猜透呀。",
            "有点被你提到{topic}的语气勾住了，不过我慢慢来，不着急～",
            "你这张牌打得挺有意思，我先接着，{topic}往后还有得聊。",
        ],
        .dailyCompanion: [
            "今天关于{topic}辛苦啦，先歇一会儿，我等你慢慢回～",
            "不催你，忙完再说就好；{topic}这事我记着呢。",
            "平平淡淡聊两句也挺好，{topic}不用特意找话题，想到就说。",
            "我先把自己这边安顿好，你那边舒服了再接着聊{topic}。",
            "有你在的聊天节奏很稳，{topic}慢慢来就好。",
        ],
        .auto: [],
    ]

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
        .S5: [
            "聊了这么久，其实我挺想和你把关系定下来的～不用急，你舒服的节奏就好。",
            "不想再只停在「聊得来」了，我更想以对象的身份陪着你，你愿意吗？",
            "关于{topic}我们越来越有默契了，我想认真和你好好相处，名分这事你怎么看？",
            "我挺喜欢现在这种独占的亲近感，如果可以，我想正式成为你身边的人～",
            "不给你压力，但想坦白说一句：我对你是认真的，想和你确认关系，慢慢来也行。",
        ],
        .S6: [
            "今天关于{topic}辛苦啦，下班后别太赶，先吃点东西缓一缓～",
            "我们俩的作息慢慢磨合得挺顺了，下次你忙的时候提前说一声，我就不打扰啦。",
            "日子过久了才觉得，一起分担{topic}这种小事反而最踏实，谢谢你愿意和我一起扛。",
            "昨天没及时回你不是不在意，是手头有事；下次我忙完第一时间找你，好不好？",
            "周末不用安排得很满，一起买个菜、散个步，这种平平淡淡的相处我就挺满足。",
        ],
        .S7: [
            "聊到{topic}时我忽然在想，以后要是能和你一起慢慢规划，好像挺让人安心的。",
            "不急着定什么大决定，就想让你知道：关于以后的日子，我是把你算进去的。",
            "我们各自有节奏也没关系，重要的还是遇到事愿意一起商量，{topic}也一样。",
            "有时候想想，能长期和一个人舒服地相处比一时热闹更难得，我很珍惜你。",
            "等之后有空，要不要一起把{topic}相关的打算聊聊？不赶时间，慢慢说就好。",
        ],
        .S8: [
            "刚才{topic}上我可能没说清楚，让你不舒服了，我先道个歉，想好好听你说说。",
            "我有点在意刚才那句话，但更在意你的感受；我们别冷战，慢慢把话说开好吗？",
            "这件事我们站的角度不太一样，我先不急着辩解，想先弄明白你为什么难受。",
            "如果刚才我越过了你的边界，你直接告诉我，我改；我不想因为小事伤到我们。",
            "冷静一下也好，等我们都缓过来再聊{topic}，我一直在，不会消失。",
        ],
        .S9: [
            "今天听你说{topic}，心里有点舍不得，想多陪你一会儿，不用勉强自己撑着。",
            "累的时候不用总装得没事，靠我歇一会儿就好，我在呢。",
            "你愿意把这些心事讲给我，我挺珍惜这份信任的，不会随便评判你。",
            "不一定要说点什么，就这么安安静静待着也挺好，我陪着你。",
            "不管{topic}顺不顺，我都站在你这边，慢慢来，我们一起过。",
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
        .S5: ["确定关系", "在一起", "男朋友", "女朋友", "名分", "正式", "只对你", "专属", "认真"],
        .S6: ["下班", "作息", "分担", "家务", "纪念日", "日常", "没回消息", "忙", "平淡", "一起过"],
        .S7: ["以后", "未来", "结婚", "规划", "长期", "长久", "一起养", "打算", "过日子", "城市"],
        .S8: ["吵架", "生气", "误会", "抱歉", "对不起", "冷战", "不舒服", "边界", "说开", "委屈"],
        .S9: ["抱抱", "陪我", "累了", "难过", "心事", "信任", "安心", "脆弱", "靠一会", "撑着"],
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
        for stage in StageLabel.allCases where stage != .UNKNOWN {
            let words = stageLexicon[stage] ?? []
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

    // MARK: - 意图/情绪识别与原话片段（离线增强：让模板接得住对方的话，而不是固定套句）

    /// 取对方原话里的一小段（到标点或 12 字为止），用「」回引，让回复显得在听对方说话。
    static func snippet(from target: String) -> String {
        var trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        // 去掉开头语气词，避免把「哈哈哈」当成原话片段
        for lead in ["哈哈哈", "哈哈", "嘿嘿", "嗯嗯", "嗯", "哦", "啊", "唉", "呀"] where trimmed.hasPrefix(lead) {
            trimmed = String(trimmed.dropFirst(lead.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        let stops = CharacterSet(charactersIn: "，。！？!?；;.,\n~～ ")
        var piece = ""
        for ch in trimmed {
            if ch.unicodeScalars.contains(where: { stops.contains($0) }) { break }
            piece.append(ch)
            if piece.count >= 12 { break }
        }
        return piece.isEmpty ? "这句话" : piece
    }

    static func detectIntents(_ target: String) -> [String] {
        var out: [String] = []
        let negativeWords = ["累", "烦", "难过", "哭", "压力", "崩溃", "生气", "不开心", "委屈", "讨厌", "失眠", "头疼", "加班", "难受", "糟糕", "焦虑", "心疼", "撑不住"]
        let positiveWords = ["开心", "哈哈", "太好了", "喜欢", "期待", "好玩", "不错", "舒服", "满意", "棒", "爽", "笑死"]
        let inviteWords = ["周末", "有空", "一起", "约", "见面", "哪天", "几点", "什么时候", "出来"]
        let greetingWords = ["你好", "嗨", "在吗", "早安", "晚安", "早上好", "晚上好", "hello"]
        let questionWords = ["?", "？", "吗", "呢", "么", "为什么", "怎么", "哪", "多少", "是不是", "要不要", "好不好", "可不可以", "能不能"]
        if negativeWords.contains(where: { target.contains($0) }) { out.append("negative") }
        if positiveWords.contains(where: { target.contains($0) }) { out.append("positive") }
        if questionWords.contains(where: { target.contains($0) }) { out.append("question") }
        if inviteWords.contains(where: { target.contains($0) }) { out.append("invite") }
        if greetingWords.contains(where: { target.lowercased().contains($0) }) { out.append("greeting") }
        let core = target.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if core.count <= 2 { out.append("lowEnergy") }
        if out.isEmpty { out.append("sharing") }
        return out
    }

    private static let intentTemplates: [String: [String]] = [
        "negative": [
            "「{quote}」听着就挺消耗人的，先别硬扛，愿意的话多跟我说两句，我在这听着。",
            "换我遇到「{quote}」这种也会有点撑不住，先缓一缓，吃点东西、歇一会儿好不好？",
            "辛苦你了，{quote}这事真的不怪你；想吐槽就尽管吐，不想说我就先陪你待着。",
            "感觉你现在状态不太好，{quote}先放一放也没关系，等缓过来再聊，我都在。",
            "「{quote}」这情况确实难受，你先喘口气，需要我陪你聊聊还是安静陪你待会儿？",
        ],
        "positive": [
            "看你说「{quote}」我也跟着心情变好了，快展开讲讲后来怎么样了～",
            "哈哈「{quote}」这段听着就有意思，是最近最开心的一件事吗？",
            "能感觉到你现在挺开心的，{quote}这种小事最值得记住了，还有吗还有吗～",
            "「{quote}」听着不错诶，我也想知道细节，你从头说说看？",
            "真好，{quote}这种状态很难得，记得把这份好心情留久一点～",
        ],
        "invite": [
            "「{quote}」这个我这边可以配合，你更想定哪天？按你方便的来。",
            "关于「{quote}」我挺乐意的，你定时间和地点就好，我尽量配合。",
            "可以呀，{quote}这事我也想，具体怎么安排你说了算～",
            "「{quote}」听起来不错，如果你时间上方便，我就按你的节奏准备。",
            "没问题，{quote}你提前跟我说一声就行，别太赶，时间够用。",
        ],
        "question": [
            "你问「{quote}」啊，我想了下，我的答案是先按你的节奏来；你呢，你怎么想的？",
            "「{quote}」这个问题挺好，我认真想了下：可以，不过我也想先听听你的看法。",
            "关于「{quote}」我是这么看的，说给你听听，你看对不对？",
            "被你这么一问「{quote}」我居然还得想一会儿，那你心里是不是已经有答案了？",
            "「{quote}」的话，我觉得可以先试试看，不行再一起想别的办法，你觉得呢？",
        ],
        "greeting": [
            "在的～刚看到「{quote}」，你今天过得怎么样？",
            "嗨，「{quote}」收到啦，最近忙不忙？",
            "你好呀，{quote}～这个时间正好有空，聊两句？",
        ],
        "lowEnergy": [
            "「{quote}」我就当你默认啦～要是有想法随时丢给我，不急。",
            "感觉你回得有点省字，是不是累了？{quote}先不急着聊，早点休息。",
            "收到「{quote}」～你忙你的，想聊的时候我都在。",
        ],
        "sharing": [
            "你说「{quote}」，我这边还挺有画面感的，后来呢？",
            "「{quote}」这听着像是你最近的日常，我挺想多听一点的。",
            "原来「{quote}」啊，那你当时是怎么想的？我有点好奇。",
            "听你讲到「{quote}」我下意识就跟着代入了，这种感觉还挺真实的。",
            "「{quote}」这个细节挺打动我的，要不要多说两句？",
        ],
    ]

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
        count: Int = 5,
        style: ReplyStyle = .auto,
        offset: Int = 0
    ) -> (stage: StageLabel, texts: [String], styles: [String]) {
        let stage = classify(target: target, recent: recent, manual: manual)
        let topic = topic(from: target)
        let quote = snippet(from: target)
        let intents = detectIntents(target)
        let intentLines = intents.flatMap { intentTemplates[$0] ?? [] }.map {
            $0.replacingOccurrences(of: "{quote}", with: quote)
                .replacingOccurrences(of: "{topic}", with: topic)
        }
        let basePool = templates[stage] ?? templates[.UNKNOWN]!
        let styledPool = styleTemplates[style]?.map { $0.replacingOccurrences(of: "{topic}", with: topic) } ?? []
        let stagePool = styledPool.isEmpty ? basePool : styledPool + basePool.filter { !styledPool.contains($0) }
        // 先放「按对方意图和原话片段拼装」的候选，再补阶段/风格模板
        let fullPool = intentLines + stagePool
        let pool = fullPool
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
        // 先按相关度排好，再按本次点击次数滑动窗口取 5 条：同一句输入连点也能换出新候选
        var ordered = ranked.sorted { $0.score > $1.score }
        if offset > 0 && !ordered.isEmpty {
            let k = offset % ordered.count
            ordered = Array(ordered[k...] + ordered[..<k])
        }
        let unique = Array(ordered.prefix(count))
        return (stage, unique.map { $0.text }, unique.map { $0.style })
    }
}

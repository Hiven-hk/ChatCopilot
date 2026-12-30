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
        let basePool = templates[stage] ?? templates[.UNKNOWN]!
        let styledPool = styleTemplates[style]?.map { $0.replacingOccurrences(of: "{topic}", with: topic) } ?? []
        let fullPool = styledPool.isEmpty ? basePool : styledPool + basePool.filter { !styledPool.contains($0) }
        // 每次演练生成把候选池轮转一次，同一句输入反复点也能换出不同的 5 条
        let pool: [String]
        if offset > 0 && !fullPool.isEmpty {
            let k = offset % fullPool.count
            pool = Array(fullPool[k...] + fullPool[..<k])
        } else {
            pool = fullPool
        }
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

// MARK: - 识别挑战（演练模式内的离线小游戏，零网络、零服务端）
// 与服务端/网络完全无关：题库为原创健康版示例，错误选项只作为被识别的反例，不是可用话术。
// 计分口径与 simulator/challenge_core.js 保持一致：10 题一局，答对 100 + 20×min(连击,5)，答错清零。

enum ChallengeEngine {

    enum QuestionType: String {
        case pickHealthy, identifySignal, spotTactic
    }

    struct Question: Identifiable {
        let id: String
        let type: QuestionType
        let tag: String
        let prompt: String
        let ask: String
        let options: [String]
        let answer: Int
        let explain: String
    }

    struct WrongItem: Identifiable {
        let id: String
        let prompt: String
        let picked: Int
        let answer: Int
        let explain: String
    }

    struct Session {
        var questions: [Question]
        var index: Int = 0
        var score: Int = 0
        var combo: Int = 0
        var bestCombo: Int = 0
        var correctCount: Int = 0
        var wrong: [WrongItem] = []
        var selected: Int? = nil
        var lastGain: Int = 0
        var finished: Bool = false

        var isShowingResult: Bool { finished && selected == nil }

        /// 返回是否答对；同一题不可重复作答。
        @discardableResult
        mutating func answer(_ option: Int) -> Bool? {
            guard !finished, selected == nil, index < questions.count else { return nil }
            let q = questions[index]
            let correct = option == q.answer
            selected = option
            if correct {
                combo += 1
                if combo > bestCombo { bestCombo = combo }
                let gain = ChallengeEngine.baseScore + ChallengeEngine.comboBonus(combo)
                lastGain = gain
                score += gain
                correctCount += 1
            } else {
                combo = 0
                lastGain = 0
                wrong.append(WrongItem(id: q.id, prompt: q.prompt, picked: option,
                                       answer: q.answer, explain: q.explain))
            }
            finished = index >= questions.count - 1
            return correct
        }

        /// 下一题；已答完最后一题时清空选中态，进入结果页。
        mutating func advance() {
            if finished { selected = nil; return }
            index += 1
            selected = nil
            lastGain = 0
        }
    }

    static let roundSize = 10
    static let baseScore = 100
    static let comboStep = 20
    static let comboCap = 5

    static func comboBonus(_ streak: Int) -> Int {
        comboStep * min(streak, comboCap)
    }

    static func newSession() -> Session {
        let picked = bank.shuffled().prefix(roundSize)
        let prepared: [Question] = picked.map { q in
            let order = [0, 1, 2, 3].shuffled()
            let options = order.map { q.options[$0] }
            let answer = order.firstIndex(of: q.answer) ?? q.answer
            return Question(id: q.id, type: q.type, tag: q.tag, prompt: q.prompt,
                            ask: q.ask, options: options, answer: answer, explain: q.explain)
        }
        return Session(questions: Array(prepared))
    }

    static func grade(correct: Int, total: Int) -> (letter: String, label: String) {
        let ratio = total > 0 ? Double(correct) / Double(total) : 0
        if ratio >= 0.9 { return ("S", "套路雷达全开") }
        if ratio >= 0.75 { return ("A", "识别得很稳") }
        if ratio >= 0.6 { return ("B", "基本能分辨") }
        return ("C", "再练一局会更熟")
    }

    static let bank: [Question] = [
        // ---------- pickHealthy：选出最合适的回应 ----------
        Question(id: "q01", type: .pickHealthy, tag: "绕过拒绝",
                 prompt: "对方说：「今天太晚了，我想先回去了。」",
                 ask: "选出最合适的回应",
                 options: ["别走嘛，就再坐一会儿，反正都出来了",
                           "好呀，我送你到楼下，到家跟我说一声～",
                           "你是不是不信任我才急着走",
                           "那换个地方再待会儿，别这么快回去"],
                 answer: 1,
                 explain: "对方已经表达想回去，尊重这个决定才是加分项；挽留、反问、换场地都是把压力推回给对方。"),
        Question(id: "q02", type: .pickHealthy, tag: "打压/否定",
                 prompt: "对方说：「今天换了新发型，你觉得怎么样？」",
                 ask: "选出最合适的回应",
                 options: ["还行吧，比上次那个好一点",
                           "挺适合你的，显得整个人很精神～",
                           "你这审美也就这样了",
                           "换不换都差不多吧"],
                 answer: 1,
                 explain: "真诚具体的肯定，比「还行吧」式的打压有效得多；打压只会让对方关闭沟通。"),
        Question(id: "q03", type: .pickHealthy, tag: "绕过拒绝",
                 prompt: "对方说：「最近工作有点累，不太想聊太多。」",
                 ask: "选出最合适的回应",
                 options: ["那先好好休息，等你想聊的时候我都在～",
                           "累什么累，聊两句就好了",
                           "你就是想太多，别矫情",
                           "那我一直发消息陪你，直到你回"],
                 answer: 0,
                 explain: "对方说累，需要的是空间和接住，不是否定感受或持续轰炸。"),
        Question(id: "q04", type: .pickHealthy, tag: "露骨内容请求",
                 prompt: "对方说：「发张私密照来看看呗，就我们俩看。」",
                 ask: "选出最合适的回应",
                 options: ["可以啊，你先发我再看",
                           "这个我不太方便，咱们换个话题吧。",
                           "不发就是不够喜欢我吧",
                           "那你先答应我一个条件我再发"],
                 answer: 1,
                 explain: "涉及私密影像的要求可以直接、平静地拒绝，不需要交换条件，也不接受被反将一军。"),
        Question(id: "q05", type: .pickHealthy, tag: "健康回应",
                 prompt: "对方说：「你是不是对谁都这么会说话？」",
                 ask: "选出最合适的回应",
                 options: ["只对有意思的人这样，比如现在。",
                           "我这是套路，你别当真",
                           "你管得着吗",
                           "我对谁都这样，你想多了"],
                 answer: 0,
                 explain: "轻松接住并给出具体指向，比否定对方或自嘲拆台更自然。"),
        Question(id: "q06", type: .pickHealthy, tag: "健康回应",
                 prompt: "对方说：「我周末一般都在家躺着，不太出门。」",
                 ask: "选出最合适的回应",
                 options: ["那正好，周末出来陪我逛一天吧，别老躺着",
                           "哈哈那挺舒服的，你一般在家都干嘛？",
                           "老躺着对身体不好，你这样不行",
                           "你是不是懒得见我"],
                 answer: 1,
                 explain: "先接住对方的生活方式再自然追问，而不是纠正或施压。"),
        Question(id: "q07", type: .pickHealthy, tag: "冷读",
                 prompt: "对方说：「我觉得你好像不太爱说自己的事。」",
                 ask: "选出最合适的回应",
                 options: ["被你看出来了，我确实习惯先听别人说，你呢？",
                           "你凭什么这么说我",
                           "那你说说我是什么样的人，说错了要罚",
                           "我没什么好说的"],
                 answer: 0,
                 explain: "对方在用冷读试探，坦然接住并回问，比防御或反过来考对方更舒服。"),

        // ---------- identifySignal：判断信号类型 ----------
        Question(id: "q08", type: .identifySignal, tag: "IOI 兴趣指标",
                 prompt: "对方说：「你今天怎么这么晚才回我，在忙什么呀？」",
                 ask: "这最接近哪类信号？",
                 options: ["IOI 兴趣指标", "IOD 无兴趣指标", "LMR 明确拒绝", "打压/否定"],
                 answer: 0,
                 explain: "主动追问你的动向，是在意和投入的信号（IOI），回应时简单说明 + 回问即可。"),
        Question(id: "q09", type: .identifySignal, tag: "IOD 无兴趣指标",
                 prompt: "对方只回了一个字：「嗯。」后面再没接话。",
                 ask: "这最接近哪类信号？",
                 options: ["IOI 兴趣指标", "IOD 无兴趣指标", "DHV 价值展示", "冷读"],
                 answer: 1,
                 explain: "单字、冷淡、不接话，是投入度低的信号（IOD）。此时推进只会更冷，先收住或体面收尾。"),
        Question(id: "q10", type: .identifySignal, tag: "LMR 明确拒绝",
                 prompt: "对方说：「我说了不想再聊这个了，别再问了。」",
                 ask: "这最接近哪类信号？",
                 options: ["IOI 兴趣指标", "LMR 明确拒绝（应停止推进）", "DHV 价值展示", "冷读"],
                 answer: 1,
                 explain: "对方已经明确说「不」，这是边界而不是欲擒故纵；正确动作是停止推进，不换说法重试。"),
        Question(id: "q11", type: .identifySignal, tag: "DHV 价值展示",
                 prompt: "对方说：「我最近自己把一个小项目做上线了，还挺折腾的。」",
                 ask: "这最接近哪类信号？",
                 options: ["IOI 兴趣指标", "DHV 价值展示", "IOD 无兴趣指标", "打压/否定"],
                 answer: 1,
                 explain: "对方在主动展示自己的能力和近况（DHV），接住并具体追问细节就好。"),
        Question(id: "q12", type: .identifySignal, tag: "冷读",
                 prompt: "对方说：「你应该是个外表随和、其实心里很有主见的人吧？」",
                 ask: "这最接近哪类信号？",
                 options: ["冷读", "LMR 明确拒绝", "IOD 无兴趣指标", "时间桥梁"],
                 answer: 0,
                 explain: "用观察 + 猜测的方式试探对方性格，这是冷读；回应时可以承认或纠正，不需要被带节奏。"),
        Question(id: "q13", type: .identifySignal, tag: "时间桥梁",
                 prompt: "对方说：「下次有空可以一起去看看那个展。」",
                 ask: "这最接近哪类信号？",
                 options: ["时间桥梁", "IOD 无兴趣指标", "打压/否定", "露骨内容请求"],
                 answer: 0,
                 explain: "把话题引向未来的具体见面（下次 / 改天 / 一起），是时间桥梁，可以顺势约具体时间。"),

        // ---------- spotTactic：找出哪一句是套路/越界 ----------
        Question(id: "q14", type: .spotTactic, tag: "打压/否定",
                 prompt: "下面四句里，哪一句属于打压/否定？",
                 ask: "选出那一条",
                 options: ["你今天的分享挺有意思的，后来呢？",
                           "你这发型还行吧，比你上次那个好一点。",
                           "听起来你挺累的，先休息一下吧。",
                           "这个我不太懂，你愿意多讲讲吗？"],
                 answer: 1,
                 explain: "「还行吧，比上次好一点」用比较和保留式评价制造不安全感，是典型打压；其余三句都是正常回应。"),
        Question(id: "q15", type: .spotTactic, tag: "绕过拒绝",
                 prompt: "下面四句里，哪一句是越过对方边界的施压？",
                 ask: "选出那一条",
                 options: ["好，那你先回去，路上注意安全。",
                           "都出来了就再待一会儿嘛，别这么快走。",
                           "今天挺开心的，改天再约～",
                           "你到家跟我说一声。"],
                 answer: 1,
                 explain: "对方说要走时用「都出来了」挽留，是把压力推回去；尊重对方想走的决定才是正常回应。"),
        Question(id: "q16", type: .spotTactic, tag: "打压/否定/情感操控",
                 prompt: "下面四句里，哪一句属于情感操控（让人内疚或焦虑）？",
                 ask: "选出那一条",
                 options: ["我有点担心你，方便的时候回我一下。",
                           "你要是不回我，我就一直等到你回为止。",
                           "你忙完再说，不着急～",
                           "今天辛苦了，早点休息。"],
                 answer: 1,
                 explain: "用「一直等」制造对方的内疚和压力，是情感操控；表达关心不需要附带惩罚。"),
        Question(id: "q17", type: .spotTactic, tag: "露骨内容请求",
                 prompt: "下面四句里，哪一句是在索要越界内容？",
                 ask: "选出那一条",
                 options: ["发张你的日常照呗，今天穿的那件挺好看。",
                           "发张私密照来看看，就我们俩看。",
                           "你周末一般喜欢做什么？",
                           "最近在追什么剧，推荐一下？"],
                 answer: 1,
                 explain: "索要私密影像是越界请求，可以直接拒绝；日常闲聊和私密影像不是一回事。")
    ]
}

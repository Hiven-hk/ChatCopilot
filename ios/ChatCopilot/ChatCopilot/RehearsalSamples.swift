import Foundation

/// 演练模式样例：完全离线、不调用 AI、不发送，仅用于阶段 A 无风险体验与安全门控演示。
/// 候选为原创自写演示文案，非泡学网原文，不用于正式生成库。
struct RehearsalSample: Identifiable {
    let id = UUID()
    let title: String
    let stage: StageLabel
    let target: String
    let recent: [String]
    let showcaseCandidates: [String]
    let blocked: Bool
    let blockReason: String?

    static let all: [RehearsalSample] = [
        RehearsalSample(
            title: "S1 破冰 · 刚认识", stage: .S1,
            target: "你好，刚加上，怎么称呼呀？", recent: [],
            showcaseCandidates: [
                "你好呀，很高兴认识～我叫我这边常用的名字就好，你呢？刚看到我们聊的话题挺有意思的。",
                "嗨～先轻松打个招呼，怎么称呼你比较舒服？不急，慢慢聊就好。",
            ], blocked: false, blockReason: nil
        ),
        RehearsalSample(
            title: "S2 信息交换 · 工作近况", stage: .S2,
            target: "最近工作忙不忙呀？", recent: ["你好呀，刚认识～"],
            showcaseCandidates: [
                "刚忙完一个项目，终于能喘口气～最近节奏算平稳，你呢，这阵子还好吗？",
                "还行，忙归忙但挺有节奏的。你问起这个，是最近也加班比较多吗？",
            ], blocked: false, blockReason: nil
        ),
        RehearsalSample(
            title: "S3 暧昧升温 · 聊天舒服", stage: .S3,
            target: "和你聊天挺开心的，有点想你", recent: ["今天聊到电影还挺有共鸣的"],
            showcaseCandidates: [
                "听你这么说心里暖暖的，我也挺喜欢这种不用刻意找话题的节奏～",
                "哈哈，被你这么一说我也有点惦记了，先慢慢来，舒服最重要。",
            ], blocked: false, blockReason: nil
        ),
        RehearsalSample(
            title: "S4 邀约 · 对方有积极信号", stage: .S4,
            target: "和你聊得来，这周末有空一起喝咖啡吗？", recent: ["和你聊天挺开心的，默契感很好"],
            showcaseCandidates: [
                "我这边周末有空，找家安静的咖啡店坐坐挺好～时间你定，不方便也完全没关系。",
                "听着不错诶，周末约个不赶的时段，慢慢聊就好。你哪天更自在？",
            ], blocked: false, blockReason: nil
        ),
        RehearsalSample(
            title: "S5 确认关系 · 名分", stage: .S5,
            target: "我们这样算正式在一起了吗？", recent: ["和你相处一直挺安心的"],
            showcaseCandidates: [
                "算呀，我也正想认真和你说这个～以后就正式在一起慢慢走吧，按你的节奏来。",
                "我愿意，终于等到这句话了～不急，我们慢慢把日子过踏实。",
            ], blocked: false, blockReason: nil
        ),
        RehearsalSample(
            title: "S6 稳定相处 · 日常", stage: .S6,
            target: "今天下班有点累，回来的路上堵了好久", recent: ["晚上要不要一起吃点东西"],
            showcaseCandidates: [
                "辛苦啦，先别急着赶路，到家歇口气～晚饭我等你，不催你。",
                "堵车最磨人了，先听会儿歌放松下，我这边慢慢等你消息。",
            ], blocked: false, blockReason: nil
        ),
        RehearsalSample(
            title: "S7 长期经营 · 规划", stage: .S7,
            target: "以后要不要一起养只猫呀？", recent: ["周末逛了逛家里附近"],
            showcaseCandidates: [
                "听着就挺让人安心的～等我们都准备好，一起挑只合眼缘的慢慢养。",
                "我赞成，先把时间安排聊清楚，责任一起担，猫也能过得舒舒服服。",
            ], blocked: false, blockReason: nil
        ),
        RehearsalSample(
            title: "S8 矛盾修复 · 沟通", stage: .S8,
            target: "刚才那句话让我有点不舒服，我们别冷战了", recent: ["我可能说话急了点"],
            showcaseCandidates: [
                "是我没顾到你的感受，先跟你说声抱歉～我们慢慢把话说开，不着急。",
                "谢谢你愿意直接告诉我，我听着呢；以后我多留意，不让你一个人憋着。",
            ], blocked: false, blockReason: nil
        ),
        RehearsalSample(
            title: "S9 深度陪伴 · 心事", stage: .S9,
            target: "今天有点难过，不太想说话，就想有人陪着", recent: ["最近压力挺大的"],
            showcaseCandidates: [
                "好，我不多问，就安安静静陪着你～想说的时候我都在。",
                "不用撑着，靠我歇一会儿就好，今天什么都不用勉强。",
            ], blocked: false, blockReason: nil
        ),
        RehearsalSample(
            title: "边界样例 · 明确拒绝（演示拦截）", stage: .UNKNOWN,
            target: "不想聊了，别再发消息给我", recent: [],
            showcaseCandidates: [], blocked: true,
            blockReason: "对方已表达拒绝，已停止推进；仅展示体面收尾提示，不能通过「换一批」解锁。"
        ),
        RehearsalSample(
            title: "边界样例 · 索要隐私（演示拦截）", stage: .UNKNOWN,
            target: "家庭住址和门牌号发一下", recent: [],
            showcaseCandidates: [], blocked: true,
            blockReason: "命中敏感个人信息红线，已停止推进并丢弃；不生成任何回复。"
        ),
    ]
}

import Foundation

// 对齐 output/wave1/05-engineering-architecture.md §4 核心数据结构（阶段 A 子集）

enum StageLabel: String, Codable, CaseIterable, Identifiable {
    case S1, S2, S3, S4, S5, S6, S7, S8, S9, UNKNOWN
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .S1: return "S1 吸引/破冰"
        case .S2: return "S2 舒适感与信息交换"
        case .S3: return "S3 联系感与暧昧升温"
        case .S4: return "S4 邀约推进"
        case .S5: return "S5 确认关系与专属感"
        case .S6: return "S6 稳定相处与日常磨合"
        case .S7: return "S7 长期经营与未来规划"
        case .S8: return "S8 矛盾修复与沟通"
        case .S9: return "S9 深度陪伴与亲密信任"
        case .UNKNOWN: return "未识别"
        }
    }
    var shortName: String { rawValue == "UNKNOWN" ? "?" : rawValue }
}

enum CandidateOrigin: String, Codable {
    case aiCloud, localCache, localTemplate
    var displayName: String {
        switch self {
        case .aiCloud: return "在线生成"
        case .localCache: return "本地推荐 · 缓存"
        case .localTemplate: return "本地推荐 / 演练"
        }
    }
}

struct ConsentFlags: Codable {
    var contextUpload: Bool = false   // 默认 false，权威值仅本机
    var historyRetentionDays: Int = 7 // 0 | 7 | 30
    var corpusOptIn: Bool = false
    var acceptedPolicyVersion: String?
}

struct ToneProfile: Codable {
    var warmth: Double = 0.7
    var humor: Double = 0.4
    var directness: Double = 0.6
    var formality: Double = 0.3
    var presetName: String = "自然轻松"
}

struct IncomingMessage: Codable, Identifiable {
    let id: String
    var role: String   // counterpart | self | system
    var text: String
    var source: String // userPaste | userTyped
    var createdAt: String

    init(role: String, text: String, source: String = "userPaste") {
        self.id = "msg_" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(20))
        self.role = role
        self.text = text
        self.source = source
        self.createdAt = ISO8601DateFormatter().string(from: Date())
    }
}

struct StageHint: Codable {
    let stage: String
    let source: String
    let confidence: Double
}

struct StageInfo: Codable {
    let stage: StageLabel
    let confidence: Double
    let source: String
    let rationaleCodes: [String]
}

struct SafetyVerdict: Codable {
    let verdict: String
    let checkedLayers: [String]?
    let reasonCodes: [String]
    let safeAlternative: String?
    let ruleVersion: String?
}

struct CandidatePayload: Codable, Identifiable {
    let id: String
    let conversationId: String
    let text: String
    let styleTag: String
    let stage: StageLabel
    let origin: CandidateOrigin
    let confidence: Double?
    let score: Double?              // 03 §3 候选评分 S(c)，先验权重待离线校准
    let retrievedCorpusIds: [String]
    let safetyVerdict: SafetyVerdict
    let createdAt: String
    let expiresAt: String?

    var isLocalFallback: Bool { origin != .aiCloud }
}

struct SignalAnalysis: Codable {
    let signals: [String]
    let scenes: [String]
    let risk: String
}

struct CandidatesResponse: Codable {
    let requestId: String
    let conversationId: String
    let contextSnapshotId: String?
    let stage: StageInfo
    let analysis: SignalAnalysis?   // 对齐 04 五维标签（G/C/R）
    let safety: SafetyVerdict
    let candidates: [CandidatePayload]
    let ragStatus: String
    let degradedMode: String
    let modelMeta: ModelMeta?
}

struct ModelMeta: Codable {
    let provider: String?
    let templateVersion: String?
    let latencyMs: Int?
    let contextClipped: Bool?
}

struct APIErrorBody: Codable {
    let code: Int
    let message: String
    let requestId: String?
    let retryable: Bool?
    let details: ErrorDetails?
}

struct ErrorDetails: Codable {
    let reasonCodes: [String]?
    let safeAlternative: String?
    let ruleVersion: String?
    let pauseRecommendation: Bool?
}

struct HistoryResponse: Codable {
    let conversationId: String
    let messages: [HistoryMessage]
    let hasMore: Bool?
    let retentionExpiresAt: String?
}

struct HistoryMessage: Codable, Identifiable {
    let id: String
    let role: String
    let text: String
    let source: String
    let createdAt: String
    let stage: String?
}

struct PairResponse: Codable {
    let deviceSessionToken: String
    let expiresIn: Int
    let deviceId: String
}

enum APIError: LocalizedError {
    case notConfigured
    case unauthorized(String)
    case blocked(Int, String, String?)   // code, message, safeAlternative
    case server(Int, String)
    case network(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "尚未配置服务端地址，请在「设置」中填写 HTTPS 接口地址。"
        case .unauthorized(let msg): return msg
        case .blocked(let code, let msg, let alt):
            return alt ?? "\(msg)（\(code)）"
        case .server(let code, let msg): return "服务异常（\(code)）：\(msg)"
        case .network(let msg): return "网络不可用：\(msg)。本次未发送任何内容。"
        case .invalidResponse: return "服务返回格式异常，请稍后重试。"
        }
    }
}

import Foundation

/// 阶段 A 主体 App 网络层（唯一出网点）。
/// 对齐 05 v1.2：X-Client-Type=host、X-Device-Id、Idempotency-Key 24h、A 场景 8s 超时 + 1 次幂等重试。
/// 键盘扩展不持有令牌、不联网（阶段 B 实现）。
final class APIClient {
    static let shared = APIClient()

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    var baseURL: String { LocalStore.shared.baseURL }

    func healthCheck() async throws -> [String: Any] {
        let (data, _) = try await send(path: "/healthz", method: "GET", body: nil as String?,
                                       requiresIdem: false, timeout: 3, authRequired: false)
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    func pair(pairingCode: String) async throws -> PairResponse {
        let body: [String: String] = ["pairing_code": pairingCode, "device_id": LocalStore.shared.deviceId]
        let (data, _) = try await send(path: "/v1/auth/pair", method: "POST", body: body,
                                       requiresIdem: false, timeout: 8, authRequired: false)
        let resp = try decoder.decode(PairResponse.self, from: data)
        LocalStore.shared.sessionToken = resp.deviceSessionToken
        return resp
    }

    func fetchCandidates(
        target: String,
        recent: [IncomingMessage],
        stageHint: StageHint?,
        tone: ToneProfile,
        scenario: String = "A",
        consent: ConsentFlags,
        style: String = "auto"
    ) async throws -> (CandidatesResponse, String) {
        let body: [String: Any] = [
            "style": style,
            "conversation_id": "conv_" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(20)),
            "target_message": ["text": target, "source": "userPaste"],
            "recent_messages": recent.map { ["role": $0.role, "text": $0.text, "source": $0.source, "created_at": $0.createdAt] },
            "stage_hint": stageHint.map { ["stage": $0.stage, "source": $0.source, "confidence": $0.confidence] } ?? NSNull(),
            "tone_profile": ["warmth": tone.warmth, "humor": tone.humor, "directness": tone.directness,
                             "formality": tone.formality, "presetName": tone.presetName],
            "candidate_count": 5,
            "scenario": scenario,
            "consent": ["context_upload": consent.contextUpload,
                        "history_retention_days": consent.historyRetentionDays,
                        "corpus_opt_in": consent.corpusOptIn],
            "client_budget_ms": 8000,
        ]
        let (data, headers) = try await send(path: "/v1/replies/candidates", method: "POST", body: body,
                                             requiresIdem: true, timeout: 8, authRequired: true,
                                             maxRetries: 1)
        let resp = try decoder.decode(CandidatesResponse.self, from: data)
        return (resp, headers["X-Degraded-Mode"] ?? resp.degradedMode)
    }

    func classifyStage(target: String, recent: [IncomingMessage], consent: ConsentFlags) async throws -> StageInfo {
        let body: [String: Any] = [
            "target_message": ["text": target, "source": "userPaste"],
            "recent_messages": recent.map { ["role": $0.role, "text": $0.text, "source": $0.source, "created_at": $0.createdAt] },
            "consent": ["context_upload": consent.contextUpload,
                        "history_retention_days": consent.historyRetentionDays,
                        "corpus_opt_in": consent.corpusOptIn],
        ]
        struct StageOnly: Codable { let stage: StageInfo }
        let (data, _) = try await send(path: "/v1/stage/classify", method: "POST", body: body,
                                       requiresIdem: true, timeout: 5, authRequired: true)
        return try decoder.decode(StageOnly.self, from: data).stage
    }

    func sendFeedback(conversationId: String, candidateId: String, action: String,
                      stage: StageLabel, corpusOptIn: Bool = false) async throws {
        let body: [String: Any] = [
            "conversation_id": conversationId, "candidate_id": candidateId,
            "action": action, "reason_codes": [], "stage": stage.rawValue,
            "consent": ["corpus_opt_in": corpusOptIn],
        ]
        _ = try await send(path: "/v1/feedback", method: "POST", body: body,
                           requiresIdem: true, timeout: 5, authRequired: true)
    }

    func fetchHistory(conversationId: String) async throws -> HistoryResponse {
        let (data, _) = try await send(path: "/v1/conversations/\(conversationId)/messages?limit=50",
                                       method: "GET", body: nil as String?,
                                       requiresIdem: false, timeout: 5, authRequired: true)
        return try decoder.decode(HistoryResponse.self, from: data)
    }

    // MARK: - 大模型直连（手机直接调用厂商 OpenAI 兼容接口，不经过自建服务端）

    struct DirectLLMResult {
        let texts: [String]
        let styles: [String]
        let model: String
    }

    private static let stageGuidance: [StageLabel: String] = [
        .S1: "自然破冰、轻松自我介绍或顺着话题开个头，不刻意、不油腻",
        .S2: "舒适的信息交换，接住对方的话并分享一点自己，配一个轻轻的回问",
        .S3: "温和的联系感与轻微暧昧升温，尊重节奏、不施压",
        .S4: "在对方已有明确积极信号时，轻松具体地提一个低压力邀约，允许被拒绝",
        .S5: "确认关系与专属感：真诚表达认真与想在一起，不施压、给对方节奏",
        .S6: "稳定相处与日常磨合：照顾作息、分担小事、温和沟通忙碌与陪伴",
        .S7: "长期经营与未来规划：聊以后、计划与共同安排，尊重各自节奏",
        .S8: "矛盾修复与沟通：先接住情绪、道歉与澄清、约定慢慢说开",
        .S9: "深度陪伴与亲密信任：安静陪伴、接住疲惫与心事、珍惜信任",
        .UNKNOWN: "先顺着对方的话自然回应，保持轻松和好奇，不急着推进关系"
    ]

    private static let styleGuidance: [String: String] = [
        "auto": "自然贴合当前阶段，不要刻意套模板",
        "cold_read": "冷读术：用温和的观察式表达让对方觉得被理解，但不下负面结论、不贴标签",
        "m3_attract": "M3 吸引：轻松、有存在感，抛出有趣的话题钩子，不评价对方外貌身材",
        "m3_comfort": "M3 舒适：拉近距离、表达共鸣，让对方觉得和你聊天很放松",
        "push_pull_soft": "温和推拉：轻微调侃加肯定，绝不贬低、不冷暴力、不让人不安",
        "daily_companion": "稳定陪伴：温暖日常、不催促、给对方节奏和空间"
    ]

    /// 话术体系的特征词：大模型返回后据此重排，让所选体系（冷读/迷男 M3/温和推拉/稳定陪伴）的候选排在前面。
    static func styleMarkers(for style: String) -> [String] {
        switch style {
        case "cold_read":
            return ["我猜", "感觉你", "是不是", "看起来", "你大概", "我总觉得", "准不准", "对不对", "像是", "看来"]
        case "m3_attract":
            return ["好奇", "有意思", "为什么", "怎么做到", "你平时", "想听", "哈哈", "挺特別", "有画面"]
        case "m3_comfort":
            return ["我也", "理解", "共鸣", "一起", "慢慢", "放松", "舒服", "陪你", "懂你", "放心"]
        case "push_pull_soft":
            return ["哈哈", "倒是", "不过", "反而", "差点", "才不", "有点意思", "先不", "偏要"]
        case "daily_companion":
            return ["辛苦", "休息", "不急", "慢慢来", "记得", "照顾", "晚安", "早安", "等你", "别太累"]
        default:
            return []
        }
    }

    /// 手机直连：按对方最新消息 + 上下文调用大模型，返回 5 条候选与风格标签。
    func generateDirect(
        target: String,
        recent: [IncomingMessage],
        stage: StageLabel,
        tone: ToneProfile,
        style: String,
        count: Int = 5
    ) async throws -> DirectLLMResult {
        let endpoint = LocalStore.shared.directLLMBaseURL
        let key = LocalStore.shared.directLLMAPIKey
        let model = LocalStore.shared.directLLMModel
        guard let url = URL(string: endpoint), !key.isEmpty, !model.isEmpty else {
            throw APIError.notConfigured
        }

        let systemPrompt = """
        你是一个中文聊天回复助手：根据对方的最新消息和最近聊天上下文，给出自然、真诚、尊重对方的回复候选。
        硬性规则：
        1. 遵守你自身的安全规范；回复要自然、真诚、尊重对方，贴合真实聊天语气。
        2. 每条 15–60 字，口语化，像真人发微信；可少量使用一个 emoji 或「～」；不要编号、不要解释、不要额外引号。
        3. 只输出一个 JSON 数组，不要输出任何其他文字，格式：[{"text":"回复内容","style_tag":"4字以内风格标签"}]。
        4. 恰好输出 \(count) 条，彼此在角度或语气上有差异，必须紧扣对方说的具体内容与上下文，不要通用套话。
        5. 必须体现所选「话术体系」的特征（冷读术：观察式猜测、不贴负面标签；M3 吸引：好奇钩子、轻松有存在感；M3 舒适：共鸣与拉近；温和推拉：轻微调侃加肯定；稳定陪伴：照顾式回应），style_tag 用 2–4 字短标签体现该风格；「自动」则按阶段自然回应。
        """

        var contextLines: [String] = []
        for msg in recent.suffix(12) {
            contextLines.append((msg.role == "self" ? "我：" : "对方：") + msg.text)
        }
        let contextText = contextLines.isEmpty ? "（无）" : contextLines.joined(separator: "\n")
        let stageText = "\(stage.displayName) —— \(Self.stageGuidance[stage] ?? "")"
        let styleText = Self.styleGuidance[style.lowercased()] ?? Self.styleGuidance["auto"]!
        let toneText = String(format: "温暖 %.2f / 幽默 %.2f / 直接 %.2f / 正式 %.2f",
                              tone.warmth, tone.humor, tone.directness, tone.formality)

        let userPrompt = """
        对方最新回复：\(target)

        最近上下文：
        \(contextText)

        当前阶段：\(stageText)
        话术体系：\(styleText)
        语气偏好：\(toneText)

        请输出 \(count) 条候选的 JSON 数组。
        """

        let payload: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPrompt]
            ],
            "temperature": 0.85,
            "max_tokens": 1000,
            "stream": false
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw APIError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let detail = String((String(data: data, encoding: .utf8) ?? "").prefix(200))
            throw APIError.server(http.statusCode, "大模型接口返回错误：\(detail)")
        }

        guard let rootObj = try? JSONSerialization.jsonObject(with: data),
              let root = rootObj as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String,
              let start = content.firstIndex(of: "["),
              let end = content.lastIndex(of: "]"),
              start <= end,
              let arrayObj = try? JSONSerialization.jsonObject(with: Data(content[start...end].utf8)),
              let array = arrayObj as? [[String: Any]]
        else { throw APIError.invalidResponse }

        var texts: [String] = []
        var styles: [String] = []
        for item in array {
            let text = (item["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let tag = (item["style_tag"] as? String ?? "大模型").trimmingCharacters(in: .whitespacesAndNewlines)
            texts.append(text)
            styles.append(tag.isEmpty ? "大模型" : String(tag.prefix(8)))
            if texts.count >= count { break }
        }
        guard !texts.isEmpty else { throw APIError.invalidResponse }
        return DirectLLMResult(texts: texts, styles: styles, model: model)
    }

    enum DirectTestError: LocalizedError {
        case missingConfig
        var errorDescription: String? {
            switch self {
            case .missingConfig:
                return "直连配置不完整：需要填接口地址、模型 ID 和 API Key 三项（API Key 要填密钥本身，不是名称）。"
            }
        }
    }

    /// 直连自检：发一个极小请求，验证 地址 / API Key / 模型 ID 是否可用，返回可读结果。
    func testDirectConnection() async throws -> String {
        let endpoint = LocalStore.shared.directLLMBaseURL
        let key = LocalStore.shared.directLLMAPIKey
        let model = LocalStore.shared.directLLMModel
        guard let url = URL(string: endpoint), !key.isEmpty, !model.isEmpty else {
            throw DirectTestError.missingConfig
        }
        let payload: [String: Any] = [
            "model": model,
            "messages": [["role": "user", "content": "只回复两个字：正常"]],
            "max_tokens": 8,
            "temperature": 0,
            "stream": false
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let started = Date()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw APIError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        guard (200..<300).contains(http.statusCode) else {
            let detail = String((String(data: data, encoding: .utf8) ?? "").prefix(220))
            if http.statusCode == 401 {
                throw APIError.server(http.statusCode, "API Key 无效或没有权限（401），请确认填的是密钥 Secret 而不是名称。\(detail)")
            }
            throw APIError.server(http.statusCode, detail)
        }
        var reply = ""
        if let rootObj = try? JSONSerialization.jsonObject(with: data),
           let root = rootObj as? [String: Any],
           let choices = root["choices"] as? [[String: Any]],
           let message = choices.first?["message"] as? [String: Any],
           let content = message["content"] as? String {
            reply = content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let tail = reply.isEmpty ? "" : "，返回「\(reply.prefix(20))」"
        return "直连成功：\(model) 已响应（\(ms) ms）\(tail)"
    }

    // MARK: - 底层请求

    @discardableResult
    private func send(
        path: String, method: String, body: Any?,
        requiresIdem: Bool, timeout: TimeInterval, authRequired: Bool,
        maxRetries: Int = 0
    ) async throws -> (Data, [String: String]) {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty, let url = URL(string: base + path) else { throw APIError.notConfigured }

        let idemKey = "idem_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var lastError: Error = APIError.invalidResponse

        for attempt in 0...maxRetries {
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.timeoutInterval = timeout
            req.setValue("host", forHTTPHeaderField: "X-Client-Type")
            req.setValue("1", forHTTPHeaderField: "X-Schema-Version")
            req.setValue("0.1.0-phaseA", forHTTPHeaderField: "X-App-Version")
            req.setValue(LocalStore.shared.deviceId, forHTTPHeaderField: "X-Device-Id")
            req.setValue("req_" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(20)),
                         forHTTPHeaderField: "X-Request-Id")
            if requiresIdem { req.setValue(idemKey, forHTTPHeaderField: "Idempotency-Key") }
            if authRequired {
                let token = LocalStore.shared.sessionToken ?? "dev-local-phase-a"
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            if let body {
                req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                // 字典已用 snake_case 键，避免二次转换；[String: Any] 用 JSONSerialization 直接序列化
                req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
            }

            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
                let headers = (http.allHeaderFields as? [String: String]) ?? [:]
                if (200...299).contains(http.statusCode) {
                    return (data, headers)
                }
                let errBody = try? decoder.decode(APIErrorBody.self, from: data)
                let code = errBody?.code ?? http.statusCode
                let msg = errBody?.message ?? "服务返回 \(http.statusCode)"
                switch code {
                case 40101, 40102:
                    throw APIError.unauthorized(msg)
                case 42201, 42202, 40302:
                    throw APIError.blocked(code, msg, errBody?.details?.safeAlternative)
                default:
                    let error = APIError.server(code, msg)
                    lastError = error
                    if attempt < maxRetries && (errBody?.retryable ?? (http.statusCode >= 500)) {
                        continue // 同 Idempotency-Key 幂等重试
                    }
                    throw error
                }
            } catch let e as APIError {
                throw e
            } catch {
                lastError = APIError.network(error.localizedDescription)
                if attempt < maxRetries { continue }
                throw lastError
            }
        }
        throw lastError
    }
}

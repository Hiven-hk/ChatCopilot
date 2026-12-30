import Foundation

/// 阶段 A 主体 App 网络层（唯一出网点）。
/// 对齐 05 v1.2：X-Client-Type=host、X-Device-Id、Idempotency-Key 24h、A 场景 8s 超时 + 1 次幂等重试。
/// 键盘扩展不持有令牌、不联网（阶段 B 实现）。
final class APIClient {
    static let shared = APIClient()

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        // 请求体字典已按服务端契约使用 snake_case 键，此处不做二次转换
        e.dateEncodingStrategy = .iso8601
        return e
    }()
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
        consent: ConsentFlags
    ) async throws -> (CandidatesResponse, String) {
        let body: [String: Any] = [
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

    // MARK: - 底层请求

    @discardableResult
    private func send<T: Encodable>(
        path: String, method: String, body: T?,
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
                // 字典已用 snake_case 键，避免二次转换
                req.httpBody = try encoder.encode(JSONAny(body))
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

/// 递归编码 [String: Any] / [Any] 等异构 JSON 值（Swift 的 [String: Any] 本身不服从 Encodable）
private struct JSONAny: Encodable {
    let value: Any
    init(_ value: Any) { self.value = value }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if value is NSNull {
            try container.encodeNil()
            return
        }
        switch value {
        case let v as [String: Any]:
            var dict: [String: JSONAny] = [:]
            for (key, sub) in v { dict[key] = JSONAny(sub) }
            try container.encode(dict)
        case let v as [Any]:
            try container.encode(v.map { JSONAny($0) })
        case let v as String:
            try container.encode(v)
        case let v as Bool:
            try container.encode(v)
        case let v as Int:
            try container.encode(v)
        case let v as Double:
            try container.encode(v)
        default:
            throw EncodingError.invalidValue(
                value,
                EncodingError.Context(codingPath: encoder.codingPath, debugDescription: "Unsupported JSON value")
            )
        }
    }
}

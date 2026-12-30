import Foundation

/// 阶段 B · App Group 共享层（M3）
/// 主体 App 原子写 outbox.json；键盘扩展在无完全访问状态下只读展示。
/// 契约与 simulator/serve.py 的 write_outbox/read_outbox 保持一致。
enum AppGroupOutbox {
    static let fileName = "outbox.json"
    static let maxAgeSeconds: TimeInterval = 2 * 60 * 60 // 2h TTL
    static let maxCandidates = 3

    /// 候选 group ID：BariStore / SideStore / AltStore 重签时可能给 group ID 追加 Team ID，
    /// 因此按顺序尝试多个候选，任一可读即用。
    static var candidateGroupIDs: [String] {
        var ids = ["group.com.chatcopilot.shared"]
        if let team = teamIdentifierFromProvisioningProfile(), !team.isEmpty {
            ids.append("group.\(team).com.chatcopilot.shared")
        }
        return ids
    }

    /// 从 embedded.mobileprovision 读取 TeamIdentifier，用于匹配重签工具追加的 group 前缀。
    private static func teamIdentifierFromProvisioningProfile() -> String? {
        guard let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let text = String(data: data, encoding: .isoLatin1),
              let keyRange = text.range(of: "<key>TeamIdentifier</key>") else { return nil }
        let tail = text[keyRange.upperBound...]
        guard let arrStart = tail.range(of: "<array>")?.upperBound,
              let arrEnd = tail[arrStart...].range(of: "</array>")?.lowerBound else { return nil }
        let inner = tail[arrStart..<arrEnd]
        guard let sStart = inner.range(of: "<string>")?.upperBound,
              let sEnd = inner[sStart...].range(of: "</string>")?.lowerBound else { return nil }
        return String(inner[sStart..<sEnd])
    }

    struct Candidate: Codable, Identifiable {
        let id: String
        let text: String
        let styleTag: String?
        let stage: String?
        let origin: String?
    }

    struct Payload: Codable {
        var schemaVersion: String
        var activeConversationId: String?
        var activeStage: String?
        var candidates: [Candidate]
        var updatedAt: String?
        var source: String?
        var note: String?

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version"
            case activeConversationId = "active_conversation_id"
            case activeStage = "active_stage"
            case candidates
            case updatedAt = "updated_at"
            case source
            case note
        }
    }

    static func containerURL() -> URL? {
        let fm = FileManager.default
        for id in candidateGroupIDs {
            if let url = fm.containerURL(forSecurityApplicationGroupIdentifier: id) {
                return url
            }
        }
        return nil
    }

    static func outboxURL() -> URL? {
        containerURL()?.appendingPathComponent(fileName, isDirectory: false)
    }

    /// 键盘只读入口：过期 / 格式错误 / 容器不可达均返回 nil，不抛错、不联网。
    static func readFresh() -> Payload? {
        guard let url = outboxURL(),
              let data = try? Data(contentsOf: url),
              var payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            return nil
        }
        if let updated = payload.updatedAt {
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let parsed = fmt.date(from: updated) ?? ISO8601DateFormatter().date(from: updated)
            if let parsed, Date().timeIntervalSince(parsed) > maxAgeSeconds {
                return nil
            }
        }
        if payload.candidates.count > maxCandidates {
            payload.candidates = Array(payload.candidates.prefix(maxCandidates))
        }
        return payload
    }

    /// 主体 App 写入口（原子写 tmp + replace）。键盘扩展永不调用本方法。
    @discardableResult
    static func write(conversationId: String?, stage: String?, candidates: [(id: String, text: String, styleTag: String, stage: String, origin: String)]) -> Bool {
        guard let url = outboxURL(), let container = containerURL() else { return false }
        try? FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        let payload = Payload(
            schemaVersion: "1",
            activeConversationId: conversationId,
            activeStage: stage,
            candidates: candidates.prefix(maxCandidates).map {
                Candidate(id: $0.id, text: $0.text, styleTag: $0.styleTag, stage: $0.stage, origin: $0.origin)
            },
            updatedAt: ISO8601DateFormatter().string(from: Date()),
            source: "phaseB_host_app",
            note: "只读展示；键盘不联网、不上传草稿、不调用生成接口（4.4.1）"
        )
        guard let data = try? JSONEncoder().encode(payload) else { return false }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(fileName + ".tmp")
        do {
            try data.write(to: tmp, options: .atomic)
            let fm = FileManager.default
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: url)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
    }

    /// 主体 App 清空 outbox（清空候选 / 拦截时调用）。
    static func clear() {
        guard let url = outboxURL() else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

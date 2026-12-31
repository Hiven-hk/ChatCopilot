import Foundation
import Security

/// 权威同意标记、设备随机 ID 与会话令牌仅存本机（Keychain / UserDefaults），不写入云日志。
final class LocalStore {
    static let shared = LocalStore()
    private let defaults = UserDefaults.standard
    private let service = "com.chatcopilot.phasea"

    private enum Key {
        static let consent = "consent_flags"
        static let baseURL = "api_base_url"
        static let rehearsal = "rehearsal_mode"
        static let deviceId = "device_install_id"
        static let sessionToken = "device_session_token"
        static let localHistory = "local_history_v1"
        static let directBaseURL = "direct_llm_base_url"
        static let directModel = "direct_llm_model"
        static let directAPIKey = "direct_llm_api_key"
    }

    var consent: ConsentFlags {
        get {
            guard let data = defaults.data(forKey: Key.consent),
                  let flags = try? JSONDecoder().decode(ConsentFlags.self, from: data) else {
                return ConsentFlags() // 默认全部关闭
            }
            return flags
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Key.consent)
            }
        }
    }

    var baseURL: String {
        get { defaults.string(forKey: Key.baseURL) ?? "" }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Key.baseURL) }
    }

    // MARK: - 大模型直连（手机直接调用厂商接口，不经过自建服务端）

    var directLLMBaseURL: String {
        get { defaults.string(forKey: Key.directBaseURL) ?? "" }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Key.directBaseURL) }
    }

    var directLLMModel: String {
        get { defaults.string(forKey: Key.directModel) ?? "" }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Key.directModel) }
    }

    /// 厂商 API Key 只存本机 Keychain，不进 UserDefaults、不进日志。
    var directLLMAPIKey: String {
        get { readKeychain(Key.directAPIKey) ?? "" }
        set {
            let v = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if v.isEmpty { deleteKeychain(Key.directAPIKey) } else { saveKeychain(Key.directAPIKey, value: v) }
        }
    }

    var hasDirectLLM: Bool {
        !directLLMBaseURL.isEmpty && !directLLMModel.isEmpty && !directLLMAPIKey.isEmpty
    }

    /// 演练模式：无联网、不调用 AI、不发送；用于阶段 A 无风险体验与安全拦截演示。
    var rehearsalMode: Bool {
        get { defaults.bool(forKey: Key.rehearsal) }
        set { defaults.set(newValue, forKey: Key.rehearsal) }
    }

    /// 随机安装 ID（非 IDFA、非硬件指纹）
    var deviceId: String {
        if let existing = defaults.string(forKey: Key.deviceId), !existing.isEmpty { return existing }
        let id = "ios_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        defaults.set(id, forKey: Key.deviceId)
        return id
    }

    var sessionToken: String? {
        get { readKeychain(Key.sessionToken) }
        set {
            if let newValue { saveKeychain(Key.sessionToken, value: newValue) }
            else { deleteKeychain(Key.sessionToken) }
        }
    }

    var localHistory: [HistoryMessage] {
        get {
            guard let data = defaults.data(forKey: Key.localHistory),
                  let items = try? JSONDecoder().decode([HistoryMessage].self, from: data) else { return [] }
            return items
        }
        set {
            if let data = try? JSONEncoder().encode(Array(newValue.prefix(50))) {
                defaults.set(data, forKey: Key.localHistory)
            }
        }
    }

    func clearAllLocalData() {
        consent = ConsentFlags()
        sessionToken = nil
        directLLMAPIKey = ""
        localHistory = []
    }

    // MARK: - Keychain（仅本机，不入云、不进崩溃报告）
    private func saveKeychain(_ key: String, value: String) {
        deleteKeychain(key)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    private func readKeychain(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func deleteKeychain(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

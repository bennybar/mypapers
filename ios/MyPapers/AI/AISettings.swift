import Foundation
import Observation
import Security

/** The AI to read papers with: the user's own key, the model, and either Claude, OpenAI or a proxy in front of it. */
struct AIConfig: Equatable, Sendable {
    var apiKey: String
    var model: String
    /** Read each new paper in the background as it comes in (off: only when asked). */
    var autoRead: Bool = false
    /** An OpenAI-compatible proxy (LiteLLM…), e.g. https://litellm.example.com/v1; blank: OpenAI itself. */
    var baseUrl: String = ""
    /** Claude directly, with an Anthropic key ([baseUrl] doesn't apply). */
    var claude: Bool = false

    var isSet: Bool { !apiKey.trimmingCharacters(in: .whitespaces).isEmpty }

    /** Where requests go: the proxy, or OpenAI. */
    var endpoint: String {
        if claude { return AIConfig.anthropic }
        var s = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s.isEmpty ? AIConfig.openAI : s
    }

    /** Who answers, for messages ("OpenAI", or the proxy's host). */
    var provider: String {
        if claude { return "Claude" }
        if baseUrl.trimmingCharacters(in: .whitespaces).isEmpty { return "OpenAI" }
        return URL(string: endpoint)?.host ?? endpoint
    }

    static let openAI = "https://api.openai.com/v1"
    static let anthropic = "https://api.anthropic.com/v1"
    static let defaultModel = "gpt-5.4-mini"
    static let defaultClaudeModel = "claude-opus-5-5"
}

/**
 * The user's own keys, OpenAI's (or a proxy's) and Claude's, kept in this phone's Keychain only (never
 * synced), and which of the two is used, the models and the proxy, in UserDefaults.
 */
@MainActor @Observable
final class AISettings {
    private(set) var config: AIConfig
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        config = AISettings.stored(defaults, claude: defaults.bool(forKey: "ai.claude"))
    }

    /** What's saved for Claude, or for OpenAI: each keeps its own key and model. */
    func stored(claude: Bool) -> AIConfig { AISettings.stored(defaults, claude: claude) }

    private static func stored(_ defaults: UserDefaults, claude: Bool) -> AIConfig {
        AIConfig(
            apiKey: Keychain.read(claude ? "claude.key" : "openai.key") ?? "",
            model: defaults.string(forKey: claude ? "ai.claudeModel" : "ai.model") ?? (claude ? AIConfig.defaultClaudeModel : AIConfig.defaultModel),
            autoRead: defaults.bool(forKey: "ai.autoRead"),
            baseUrl: claude ? "" : defaults.string(forKey: "ai.baseUrl") ?? "",
            claude: claude
        )
    }

    func save(_ c: AIConfig) {
        let key = c.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = c.claude ? "claude.key" : "openai.key"
        if key.isEmpty { Keychain.delete(account) } else { Keychain.write(account, key) }
        defaults.set(c.model.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty, forKey: c.claude ? "ai.claudeModel" : "ai.model")
        defaults.set(c.autoRead, forKey: "ai.autoRead")
        if !c.claude { defaults.set(c.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "ai.baseUrl") }
        defaults.set(c.claude, forKey: "ai.claude")
        config = stored(claude: c.claude)
    }
}

/** A few strings in the Keychain, readable only on this device after its first unlock. */
enum Keychain {
    private static let service = "com.bennybar.mypapers"

    static func read(_ account: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ account: String, _ value: String) {
        delete(account)
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
            kSecValueData as String: Data(value.utf8), kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func delete(_ account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}

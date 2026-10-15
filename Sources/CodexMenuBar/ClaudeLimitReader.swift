import CryptoKit
import Foundation
import LocalAuthentication
import Security

struct ClaudeLimitState {
    var limits: [NamedLimitBucket] = []
    var observedAt: Date?
    var message = "Sign in with Claude Code or Orca, then click Refresh."
    var extraUsageText: String?
    var isStale = false
    var credentialID: String?
    var sourceName = "Claude Code"

    static let empty = ClaudeLimitState()
}

enum ClaudeLimitReadResult {
    case success(ClaudeLimitState)
    case failure(message: String, cachedCredentialID: String?)
}

final class ClaudeLimitReader: @unchecked Sendable {
    typealias KeychainRead = @Sendable (String, String?, Bool) -> (Data?, OSStatus)

    private let keychainRead: KeychainRead
    private let home: URL
    private let session: URLSession
    private let lock = NSLock()
    private var suspended = false
    private var activeTask: URLSessionDataTask?

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, session: URLSession = .shared,
         keychainRead: @escaping KeychainRead = ClaudeLimitReader.readKeychain) {
        self.home = home
        self.session = session
        self.keychainRead = keychainRead
    }

    func setSuspended(_ value: Bool) {
        lock.lock()
        suspended = value
        let task = value ? activeTask : nil
        lock.unlock()
        task?.cancel()
    }

    func readLatest(allowKeychainPrompt: Bool = false) -> ClaudeLimitReadResult {
        lock.lock()
        let paused = suspended
        lock.unlock()
        guard !paused else { return .failure(message: "Quota refresh paused.", cachedCredentialID: nil) }
        let selection: CredentialSelection
        switch readCredentialSelection(allowKeychainPrompt: allowKeychainPrompt) {
        case .success(let value): selection = value
        case .failure(let failure): return .failure(message: failure.message, cachedCredentialID: nil)
        }
        let credentials = selection.credentials
        let identity = SHA256.hash(data: Data(credentials.accessToken.utf8)).map { String(format: "%02x", $0) }.joined()
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        request.timeoutInterval = 10
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let finished = DispatchSemaphore(value: 0)
        let result = URLResultBox()
        lock.lock()
        guard !suspended else { lock.unlock(); return .failure(message: "Quota refresh paused.", cachedCredentialID: identity) }
        let task = session.dataTask(with: request) { data, response, _ in
            result.data = data
            result.response = response
            finished.signal()
        }
        activeTask = task
        task.resume()
        lock.unlock()
        defer {
            lock.lock()
            activeTask = nil
            lock.unlock()
        }
        guard finished.wait(timeout: .now() + 11) == .success else {
            task.cancel()
            return .failure(message: "Claude quota request timed out.", cachedCredentialID: identity)
        }
        guard let http = result.response as? HTTPURLResponse else {
            return .failure(message: "Claude quota request failed. Try Refresh.", cachedCredentialID: identity)
        }
        guard (200..<300).contains(http.statusCode) else {
            switch http.statusCode {
            case 401, 403:
                return .failure(message: "Claude usage access denied. Sign in again with Claude Code.", cachedCredentialID: nil)
            case 429:
                return .failure(message: "Claude rate limited this request. Try again later.", cachedCredentialID: identity)
            default:
                return .failure(message: "Claude quota service unavailable (HTTP \(http.statusCode)).", cachedCredentialID: identity)
            }
        }
        guard let data = result.data, var state = Self.decodeUsage(from: data) else {
            return .failure(message: "Claude did not return measured quota data.", cachedCredentialID: identity)
        }
        state.credentialID = identity
        state.sourceName = selection.sourceName
        return .success(state)
    }

    struct CredentialSelection {
        var credentials: Credentials
        var sourceName: String
    }

    struct CredentialFailure: Error { var message: String }

    func readCredentialSelection(allowKeychainPrompt: Bool = false) -> Result<CredentialSelection, CredentialFailure> {
        let environment = ProcessInfo.processInfo.environment
        let directory = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        let explicitAccount = environment["CODEX_MENU_BAR_CLAUDE_ACCOUNT_ID"].flatMap { $0.isEmpty ? nil : $0 }
        let config = directory.map { URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath) }
            ?? home.appendingPathComponent(".claude")
        var defaultFailure = "Sign in with Claude Code or Orca, then click Refresh."
        if explicitAccount == nil {
            let file = config.appendingPathComponent(".credentials.json")
            let data: Data?
            if FileManager.default.fileExists(atPath: file.path) {
                data = try? Data(contentsOf: file)
            } else if directory == nil {
                let (value, status) = keychainRead("Claude Code-credentials", nil, allowKeychainPrompt)
                data = value
                if status != errSecSuccess && status != errSecItemNotFound {
                    defaultFailure = "Click Refresh to allow access to Claude credentials in Keychain."
                }
            } else {
                data = nil
            }
            if let data, let credentials = Self.decodeCredentials(from: data) {
                if Self.isUnexpired(credentials) {
                    return .success(CredentialSelection(credentials: credentials, sourceName: "Claude Code"))
                }
                defaultFailure = "Claude login expired. Sign in again with Claude Code."
            }
            // An explicit CLI profile must never silently switch to an Orca account.
            if directory != nil { return .failure(CredentialFailure(message: defaultFailure)) }
        }
        let base = home.appendingPathComponent("Library/Application Support/orca/claude-accounts")
        let accounts = ((try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? [])
            .filter { UUID(uuidString: $0.lastPathComponent) != nil &&
                FileManager.default.fileExists(atPath: $0.appendingPathComponent("auth/.orca-managed-claude-auth").path) }
            .map(\.lastPathComponent).sorted()
        let account: String
        if let explicitAccount {
            guard accounts.contains(explicitAccount) else {
                return .failure(CredentialFailure(message: "The selected Orca Claude account is not available."))
            }
            account = explicitAccount
        } else if accounts.count == 1 {
            account = accounts[0]
        } else if accounts.count > 1 {
            return .failure(CredentialFailure(message: "Multiple Orca accounts found. Set CODEX_MENU_BAR_CLAUDE_ACCOUNT_ID to select one."))
        } else {
            return .failure(CredentialFailure(message: defaultFailure))
        }
        let (data, status) = keychainRead("Orca Claude Code Managed Credentials", account, allowKeychainPrompt)
        guard status == errSecSuccess, let data, let credentials = Self.decodeCredentials(from: data) else {
            return .failure(CredentialFailure(message: "Click Refresh to allow Orca Claude credentials in Keychain."))
        }
        guard Self.isUnexpired(credentials) else {
            return .failure(CredentialFailure(message: "Orca Claude login expired. Sign in again in Orca."))
        }
        return .success(CredentialSelection(credentials: credentials, sourceName: "Orca"))
    }

    private static func isUnexpired(_ credentials: Credentials) -> Bool {
        credentials.expiresAt.map { $0 > Date().timeIntervalSince1970 * 1000 } ?? true
    }

    static func readKeychain(service: String, account: String?, allowPrompt: Bool) -> (Data?, OSStatus) {
        let context = LAContext()
        context.interactionNotAllowed = !allowPrompt
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationUI as String: allowPrompt ? kSecUseAuthenticationUIAllow : kSecUseAuthenticationUIFail,
            kSecUseAuthenticationContext as String: context
        ]
        if let account { query[kSecAttrAccount as String] = account }
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (item as? Data, status)
    }

    struct Credentials: Decodable {
        var accessToken: String
        var expiresAt: Double?
    }

    static func decodeCredentials(from data: Data) -> Credentials? {
        struct Envelope: Decodable { var claudeAiOauth: Credentials? }
        guard let value = try? JSONDecoder().decode(Envelope.self, from: data).claudeAiOauth,
              !value.accessToken.isEmpty else { return nil }
        return value
    }

    static func decodeUsage(from data: Data, observedAt: Date = Date()) -> ClaudeLimitState? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let known: [(String, String, Double)] = [
            ("five_hour", "5h limit", 300), ("seven_day", "Weekly limit", 10_080),
            ("seven_day_sonnet", "Sonnet weekly", 10_080), ("seven_day_opus", "Opus weekly", 10_080),
            ("seven_day_oauth_apps", "OAuth apps weekly", 10_080),
            ("seven_day_cowork", "Cowork weekly", 10_080), ("seven_day_routines", "Routines weekly", 10_080)
        ]
        var limits: [NamedLimitBucket] = []
        for (key, title, minutes) in known {
            guard let payload = json[key] as? [String: Any],
                  let used = payload["utilization"] as? NSNumber,
                  CFGetTypeID(used) != CFBooleanGetTypeID(), used.doubleValue.isFinite, used.doubleValue >= 0 else { continue }
            let formatter = ISO8601DateFormatter()
            let rawReset = payload["resets_at"] as? String
            var reset = rawReset.flatMap { formatter.date(from: $0) }
            if reset == nil {
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                reset = rawReset.flatMap { formatter.date(from: $0) }
            }
            limits.append(NamedLimitBucket(name: title, bucket: LimitBucket(
                usedPercent: used.doubleValue, windowMinutes: minutes, resetAt: reset?.timeIntervalSince1970)))
        }
        guard !limits.isEmpty else { return nil }
        var state = ClaudeLimitState(limits: limits, observedAt: observedAt, message: "")
        if let extra = json["extra_usage"] as? [String: Any], extra["is_enabled"] as? Bool == true {
            let spent = (extra["used_credits"] as? NSNumber).map { $0.doubleValue / 100 }
            let limit = (extra["monthly_limit"] as? NSNumber).map { $0.doubleValue / 100 }
            state.extraUsageText = "Extra usage: \(quotaMoneyText(spent)) / \(quotaMoneyText(limit))"
        }
        return state
    }
}

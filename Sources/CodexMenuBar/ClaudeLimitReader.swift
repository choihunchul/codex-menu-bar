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

    typealias KeychainWrite = @Sendable (String, Data, Bool) -> OSStatus

    private let keychainWrite: KeychainWrite
    private let allowSharedKeychainRenewal: Bool
    private let readLock = NSLock()
    private let keychainRead: KeychainRead
    private let home: URL
    private let session: URLSession
    private let lock = NSLock()
    private var suspended = false
    private var activeTask: URLSessionDataTask?

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, session: URLSession = .shared,
         keychainRead: @escaping KeychainRead = ClaudeLimitReader.readKeychain,
         keychainWrite: @escaping KeychainWrite = ClaudeLimitReader.writeKeychain,
         allowSharedKeychainRenewal: Bool = false) {
        self.home = home
        self.session = session
        self.keychainRead = keychainRead
        self.keychainWrite = keychainWrite
        self.allowSharedKeychainRenewal = allowSharedKeychainRenewal
    }

    func setSuspended(_ value: Bool) {
        lock.lock()
        suspended = value
        let task = value ? activeTask : nil
        lock.unlock()
        task?.cancel()
    }

    func readLatest(allowKeychainPrompt: Bool = false) -> ClaudeLimitReadResult {
        readLock.lock()
        defer { readLock.unlock() }
        guard !isSuspended else { return .failure(message: "Quota refresh paused.", cachedCredentialID: nil) }
        var selection: CredentialSelection
        switch readCredentialSelection(allowKeychainPrompt: allowKeychainPrompt, allowExpiredDirectLogin: true) {
        case .success(let value): selection = value
        case .failure(let failure): return .failure(message: failure.message, cachedCredentialID: nil)
        }
        do {
            // Ad-hoc macOS apps change the shared item's partition ACL on a data
            // update. Do not rotate a token we cannot safely persist for the CLI.
            let canRenew: Bool
            switch selection.storage {
            case .file: canRenew = true
            case .keychain: canRenew = allowSharedKeychainRenewal
            case nil: canRenew = false
            }
            guard Self.isUnexpired(selection.credentials) || canRenew else {
                return .failure(message: "Claude login expired. Open Claude Code to renew it.", cachedCredentialID: nil)
            }
            var hasRefreshed = false
            if selection.credentials.expiresAt.map({ $0 <= Date().timeIntervalSince1970 * 1000 + 60_000 }) == true,
               canRenew, selection.credentials.refreshToken?.isEmpty == false {
                selection = try refresh(selection, allowPrompt: allowKeychainPrompt)
                hasRefreshed = true
            }
            for attempt in 0...1 {
                let identity = SHA256.hash(data: Data(selection.credentials.accessToken.utf8))
                    .map { String(format: "%02x", $0) }.joined()
                var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
                request.setValue("Bearer \(selection.credentials.accessToken)", forHTTPHeaderField: "Authorization")
                request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                let (data, http) = try perform(request)
                if http.statusCode == 401, attempt == 0, !hasRefreshed, canRenew,
                   selection.credentials.refreshToken?.isEmpty == false {
                    selection = try refresh(selection, allowPrompt: allowKeychainPrompt)
                    hasRefreshed = true
                    continue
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
                guard var state = Self.decodeUsage(from: data) else {
                    return .failure(message: "Claude did not return measured quota data.", cachedCredentialID: identity)
                }
                state.credentialID = identity
                state.sourceName = selection.sourceName
                return .success(state)
            }
        } catch let error as CredentialFailure {
            let identity = Self.isUnexpired(selection.credentials)
                ? SHA256.hash(data: Data(selection.credentials.accessToken.utf8)).map { String(format: "%02x", $0) }.joined() : nil
            return .failure(message: error.message, cachedCredentialID: identity)
        } catch {
            return .failure(message: "Claude token refresh failed. Try Refresh.", cachedCredentialID: nil)
        }
        return .failure(message: "Claude usage access denied. Sign in again with Claude Code.", cachedCredentialID: nil)
    }

    private var isSuspended: Bool {
        lock.lock()
        defer { lock.unlock() }
        return suspended
    }

    private func perform(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        var request = request
        request.timeoutInterval = 10
        let finished = DispatchSemaphore(value: 0)
        let result = URLResultBox()
        lock.lock()
        guard !suspended else {
            lock.unlock()
            throw CredentialFailure(message: "Quota refresh paused.")
        }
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
            throw CredentialFailure(message: "Claude request timed out. Try Refresh.")
        }
        guard let response = result.response as? HTTPURLResponse, let data = result.data else {
            throw CredentialFailure(message: "Claude request failed. Try Refresh.")
        }
        return (data, response)
    }

    enum CredentialStorage { case file(URL), keychain }

    struct CredentialSelection {
        var credentials: Credentials
        var sourceName: String
        var storage: CredentialStorage? = nil
    }

    private func refresh(_ selection: CredentialSelection, allowPrompt: Bool) throws -> CredentialSelection {
        guard let storage = selection.storage,
              let refreshToken = selection.credentials.refreshToken, !refreshToken.isEmpty else {
            throw CredentialFailure(message: "Claude login expired. Sign in again with Claude Code.")
        }
        // Re-read before exchanging a rotating refresh token: Claude Code may have renewed it.
        if let current = readStored(storage, allowPrompt: allowPrompt),
           let credentials = Self.decodeCredentials(from: current),
           credentials.accessToken != selection.credentials.accessToken, Self.isUnexpired(credentials) {
            return CredentialSelection(credentials: credentials, sourceName: selection.sourceName, storage: storage)
        }
        var request = URLRequest(url: URL(string: "https://platform.claude.com/v1/oauth/token")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body = ["grant_type": "refresh_token", "refresh_token": refreshToken,
                    "client_id": selection.credentials.clientId ?? "9d1c250a-e61b-44d9-88ed-5944d1962f5e"]
        if let scopes = selection.credentials.scopes, !scopes.isEmpty { body["scope"] = scopes.joined(separator: " ") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try perform(request)
        guard response.statusCode == 200 else {
            if let current = readStored(storage, allowPrompt: allowPrompt),
               let credentials = Self.decodeCredentials(from: current),
               credentials.accessToken != selection.credentials.accessToken, Self.isUnexpired(credentials) {
                return CredentialSelection(credentials: credentials, sourceName: selection.sourceName, storage: storage)
            }
            throw CredentialFailure(message: [400, 401, 403].contains(response.statusCode)
                ? "Claude login can no longer be renewed. Sign in again with Claude Code."
                : "Claude token refresh unavailable (HTTP \(response.statusCode)). Try later.")
        }
        // Do not replace a different login written while the network request was in flight.
        guard let current = readStored(storage, allowPrompt: allowPrompt),
              let currentCredentials = Self.decodeCredentials(from: current) else {
            throw CredentialFailure(message: "Claude credentials changed during refresh. Try Refresh.")
        }
        if currentCredentials.accessToken != selection.credentials.accessToken {
            guard Self.isUnexpired(currentCredentials) else {
                throw CredentialFailure(message: "Claude credentials changed during refresh. Try Refresh.")
            }
            return CredentialSelection(credentials: currentCredentials, sourceName: selection.sourceName, storage: storage)
        }
        // Merge against the newest envelope to preserve unrelated credential metadata.
        let toSave = try Self.mergingRefresh(data, into: current)
        switch storage {
        case .file(let url):
            try toSave.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        case .keychain:
            guard keychainWrite("Claude Code-credentials", toSave, allowPrompt) == errSecSuccess else {
                throw CredentialFailure(message: "Could not save renewed Claude login. Click Refresh to allow Keychain access.")
            }
        }
        guard let credentials = Self.decodeCredentials(from: toSave) else {
            throw CredentialFailure(message: "Claude returned invalid refreshed credentials.")
        }
        return CredentialSelection(credentials: credentials, sourceName: selection.sourceName, storage: storage)
    }

    private func readStored(_ storage: CredentialStorage, allowPrompt: Bool) -> Data? {
        switch storage {
        case .file(let url): return try? Data(contentsOf: url)
        case .keychain: return keychainRead("Claude Code-credentials", nil, allowPrompt).0
        }
    }

    static func mergingRefresh(_ response: Data, into envelope: Data, now: Date = Date()) throws -> Data {
        guard let payload = try JSONSerialization.jsonObject(with: response) as? [String: Any],
              let access = payload["access_token"] as? String, !access.isEmpty,
              let expires = payload["expires_in"] as? NSNumber, CFGetTypeID(expires) != CFBooleanGetTypeID(),
              expires.doubleValue.isFinite, expires.doubleValue > 0, expires.doubleValue <= 31_536_000,
              var json = try JSONSerialization.jsonObject(with: envelope) as? [String: Any],
              var oauth = json["claudeAiOauth"] as? [String: Any] else {
            throw CredentialFailure(message: "Claude returned invalid refreshed credentials.")
        }
        oauth["accessToken"] = access
        oauth["expiresAt"] = (now.timeIntervalSince1970 + expires.doubleValue) * 1000
        if let rotated = payload["refresh_token"] as? String {
            guard !rotated.isEmpty else { throw CredentialFailure(message: "Claude returned invalid refreshed credentials.") }
            oauth["refreshToken"] = rotated
        }
        if let lifetime = payload["refresh_token_expires_in"] as? NSNumber,
           CFGetTypeID(lifetime) != CFBooleanGetTypeID(), lifetime.doubleValue.isFinite,
           lifetime.doubleValue > 0 {
            oauth["refreshTokenExpiresAt"] = (now.timeIntervalSince1970 + lifetime.doubleValue) * 1000
        }
        if let scope = payload["scope"] as? String { oauth["scopes"] = scope.split(separator: " ").map(String.init) }
        json["claudeAiOauth"] = oauth
        return try JSONSerialization.data(withJSONObject: json)
    }

    struct CredentialFailure: Error { var message: String }

    func readCredentialSelection(allowKeychainPrompt: Bool = false, allowExpiredDirectLogin: Bool = false) -> Result<CredentialSelection, CredentialFailure> {
        let environment = ProcessInfo.processInfo.environment
        let directory = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        let explicitAccount = environment["CODEX_MENU_BAR_CLAUDE_ACCOUNT_ID"].flatMap { $0.isEmpty ? nil : $0 }
        let config = directory.map { URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath) }
            ?? home.appendingPathComponent(".claude")
        var defaultFailure = "Sign in with Claude Code or Orca, then click Refresh."
        if explicitAccount == nil {
            let file = config.appendingPathComponent(".credentials.json")
            var data: Data?
            var storage = CredentialStorage.file(file)
            if FileManager.default.fileExists(atPath: file.path) {
                data = try? Data(contentsOf: file)
            }
            // Older CLI installs can leave a stale file after login moves to Keychain.
            if directory == nil && !(data.flatMap(Self.decodeCredentials).map(Self.isUnexpired) ?? false) {
                let (value, status) = keychainRead("Claude Code-credentials", nil, allowKeychainPrompt)
                if let value, let candidate = Self.decodeCredentials(from: value),
                   Self.isUnexpired(candidate) || (allowExpiredDirectLogin && candidate.refreshToken?.isEmpty == false) {
                    data = value
                    storage = .keychain
                }
                if status != errSecSuccess && status != errSecItemNotFound {
                    defaultFailure = "Click Refresh to allow access to Claude credentials in Keychain."
                }
            }
            if let data, let credentials = Self.decodeCredentials(from: data) {
                if Self.isUnexpired(credentials) || (allowExpiredDirectLogin && credentials.refreshToken?.isEmpty == false) {
                    return .success(CredentialSelection(credentials: credentials, sourceName: "Claude Code", storage: storage))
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
        if service == "Claude Code-credentials", account == nil {
            return ClaudeKeychainReader.read(allowPrompt: allowPrompt)
        }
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

    static func writeKeychain(service: String, data: Data, allowPrompt: Bool) -> OSStatus {
        let context = LAContext()
        context.interactionNotAllowed = !allowPrompt
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecUseAuthenticationContext as String: context]
        return SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    }

    struct Credentials: Decodable {
        var accessToken: String
        var expiresAt: Double?
        var refreshToken: String?
        var scopes: [String]?
        var clientId: String?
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

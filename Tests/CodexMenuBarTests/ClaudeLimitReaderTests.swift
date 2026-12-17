import Foundation
import Testing
@testable import CodexMenuBar

@Suite("Claude subscription quotas")
struct ClaudeLimitReaderTests {
    @Test("An expired legacy file does not hide a fresh Keychain login")
    func staleFileFallsBackToKeychain() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try Data(#"{"claudeAiOauth":{"accessToken":"old-file","expiresAt":1}}"#.utf8)
            .write(to: config.appendingPathComponent(".credentials.json"))
        let fresh = Data(#"{"claudeAiOauth":{"accessToken":"fresh-keychain","expiresAt":9999999999999}}"#.utf8)
        let reader = ClaudeLimitReader(home: home, keychainRead: { service, _, _ in
            service == "Claude Code-credentials" ? (fresh, 0) : (nil, -25300)
        })
        let selection = try reader.readCredentialSelection().get()
        #expect(selection.sourceName == "Claude Code")
        #expect(selection.credentials.accessToken == "fresh-keychain")
    }

    @Test("Uses the sole managed Orca account when default credentials are empty or expired")
    func managedOrcaCredentials() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let account = UUID().uuidString
        try makeManagedAccount(home: home, id: account)
        let managed = Data(#"{"claudeAiOauth":{"accessToken":"orca-test","expiresAt":9999999999999}}"#.utf8)
        for invalid in [
            #"{"claudeAiOauth":{"accessToken":"","expiresAt":0}}"#,
            #"{"claudeAiOauth":{"accessToken":"expired-default","expiresAt":1}}"#
        ] {
            let defaultData = Data(invalid.utf8)
            let reader = ClaudeLimitReader(home: home, keychainRead: { service, id, _ in
                if service == "Claude Code-credentials" { return (defaultData, 0) }
                return service == "Orca Claude Code Managed Credentials" && id == account ? (managed, 0) : (nil, -25300)
            })
            let selection = try reader.readCredentialSelection().get()
            #expect(selection.sourceName == "Orca")
            #expect(selection.credentials.accessToken == "orca-test")
        }
    }

    @Test("Keeps a valid default login and does not guess between managed accounts")
    func accountSelection() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try makeManagedAccount(home: home, id: UUID().uuidString)
        try makeManagedAccount(home: home, id: UUID().uuidString)
        let valid = Data(#"{"claudeAiOauth":{"accessToken":"default-test","expiresAt":9999999999999}}"#.utf8)
        let reader = ClaudeLimitReader(home: home, keychainRead: { service, _, _ in
            service == "Claude Code-credentials" ? (valid, 0) : (nil, -25300)
        })
        #expect(try reader.readCredentialSelection().get().sourceName == "Claude Code")
        let missing = ClaudeLimitReader(home: home, keychainRead: { _, _, _ in (nil, -25300) })
        switch missing.readCredentialSelection() {
        case .success: Issue.record("Must not pick an arbitrary Orca account")
        case .failure(let error): #expect(error.message.contains("Multiple Orca accounts"))
        }
    }

    private func makeManagedAccount(home: URL, id: String) throws {
        let directory = home.appendingPathComponent("Library/Application Support/orca/claude-accounts/\(id)/auth")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: directory.appendingPathComponent(".orca-managed-claude-auth"))
    }

    @Test("Maps session, weekly, model quotas and cents-based extra usage")
    func measuredQuotas() throws {
        let json = #"""
        {"five_hour":{"utilization":12.5,"resets_at":"2026-10-15T12:30:00.000Z"},
         "seven_day":{"utilization":43,"resets_at":"2026-10-20T12:30:00Z"},
         "seven_day_sonnet":{"utilization":0,"resets_at":null},
         "seven_day_opus":null,
         "extra_usage":{"is_enabled":true,"used_credits":1234,"monthly_limit":5000}}
        """#
        let now = Date(timeIntervalSince1970: 100)
        let state = try #require(ClaudeLimitReader.decodeUsage(from: Data(json.utf8), observedAt: now))
        #expect(state.limits.map(\.name) == ["5h limit", "Weekly limit", "Sonnet weekly"])
        #expect(state.limits[0].bucket.usedPercent == 12.5)
        #expect(state.limits[0].bucket.remainingPercent == 87.5)
        #expect(state.limits[0].bucket.windowMinutes == 300)
        #expect(state.limits[0].bucket.resetAt == ISO8601DateFormatter().date(from: "2026-10-15T12:30:00Z")?.timeIntervalSince1970)
        #expect(state.limits[1].bucket.windowMinutes == 10_080)
        #expect(state.limits[2].bucket.remainingPercent == 100)
        #expect(state.limits[2].bucket.resetAt == nil)
        #expect(state.extraUsageText == "Extra usage: $12.34 / $50.00")
        #expect(state.observedAt == now)
    }

    @Test("Does not invent quotas for null, malformed or non-measurement responses")
    func missingMeasurement() {
        for json in [#"{}"#, #"{"five_hour":null,"seven_day":{"utilization":null}}"#,
                     #"{"five_hour":{"utilization":true},"seven_day":{"utilization":-1}}"#,
                     #"{"error":{"type":"authentication_error"}}"#] {
            #expect(ClaudeLimitReader.decodeUsage(from: Data(json.utf8)) == nil)
        }
    }

    @Test("Uses only Claude subscription credentials, preserving token expiration")
    func subscriptionCredentials() throws {
        let data = Data(#"{"claudeAiOauth":{"accessToken":"test-token","expiresAt":1792029999000}}"#.utf8)
        let creds = try #require(ClaudeLimitReader.decodeCredentials(from: data))
        #expect(creds.accessToken == "test-token")
        #expect(creds.expiresAt == 1792029999000)
        for json in [#"{"mcpOAuth":{}}"#, #"{"claudeAiOauth":{"accessToken":""}}"#] {
            #expect(ClaudeLimitReader.decodeCredentials(from: Data(json.utf8)) == nil)
        }
    }

    @Test("Suspended readers do not touch Keychain or network")
    func suspended() {
        let reader = ClaudeLimitReader(home: URL(fileURLWithPath: "/nonexistent"))
        reader.setSuspended(true)
        switch reader.readLatest(allowKeychainPrompt: true) {
        case .success: Issue.record("Suspended refresh returned usage")
        case .failure(let message, _): #expect(message == "Quota refresh paused.")
        }
    }
}

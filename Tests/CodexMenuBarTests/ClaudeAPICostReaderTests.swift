import Foundation
import Testing
@testable import CodexMenuBar

@Suite("Claude API cost reader")
struct ClaudeAPICostReaderTests {
    @Test("Decodes cent amounts, models, and paging")
    func decodePage() throws {
        let data = Data(#"""
        {"data":[
          {"group":{"model":"claude-opus-5-5"},"cost":{"currency":"USD","amount":"41280.000000","list_amount":"51600.000000"}},
          {"group":{"model":null},"cost":{"currency":"USD","amount":"120.500000"}},
          {"group":{"model":"x"},"cost":{"currency":"USD","amount":"bad"}}
        ],"has_more":true,"next_page":"page_abc","data_refreshed_at":"2026-09-18T16:02:11Z"}
        """#.utf8)
        let page = try #require(ClaudeAPICostReader.decodeCostPage(data))
        #expect(page.rows.count == 2)
        #expect(page.rows[0].model == "claude-opus-5-5")
        #expect(page.rows[0].cents == 41280)
        #expect(page.rows[1].model == nil)
        #expect(page.nextPage == "page_abc")
        #expect(page.refreshedAt == ISO8601DateFormatter().date(from: "2026-09-18T16:02:11Z"))
        let last = try #require(ClaudeAPICostReader.decodeCostPage(Data(#"{"data":[],"has_more":false,"next_page":"x","data_refreshed_at":null}"#.utf8)))
        #expect(last.nextPage == nil)
        #expect(last.refreshedAt == nil)
        #expect(ClaudeAPICostReader.decodeCostPage(Data("{}".utf8)) == nil)
    }

    @Test("Stores the admin key owner-only and prefers the environment")
    func keyStorage() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(ClaudeAPICostReader.readAdminKey(home: home, environment: [:]) == nil)
        try ClaudeAPICostReader.saveAdminKey("  sk-ant-admin-test \n", home: home)
        #expect(ClaudeAPICostReader.readAdminKey(home: home, environment: [:]) == "sk-ant-admin-test")
        let attributes = try FileManager.default.attributesOfItem(atPath: ClaudeAPICostReader.keyFileURL(home: home).path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(ClaudeAPICostReader.readAdminKey(home: home, environment: ["ANTHROPIC_ADMIN_KEY": "env-key"]) == "env-key")
        try ClaudeAPICostReader.saveAdminKey("", home: home)
        #expect(ClaudeAPICostReader.readAdminKey(home: home, environment: [:]) == nil)
        let state = ClaudeAPICostReader(home: home).read()
        #expect(!state.isConfigured)
    }

    @Test("Formats month, today, and top model")
    func text() {
        let state = ClaudeAPICostState(monthUSD: 412.8, todayUSD: 1.2, topModels: [(model: "claude-opus-5-5", usd: 400)])
        #expect(claudeAPICostText(state) == "API spend: $412.80 this month · Today: $1.20 · opus-5-5 $400.00")
        #expect(claudeAPICostText(ClaudeAPICostState(message: "x")) == "x")
    }
}

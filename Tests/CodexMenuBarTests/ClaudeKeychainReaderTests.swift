import Foundation
import Testing
@testable import CodexMenuBar

@Suite("Claude Keychain prompt prevention")
struct ClaudeKeychainReaderTests {
    @Test("Background access requires an unlocked Keychain and both forms of permission")
    func backgroundPermissions() {
        #expect(ClaudeKeychainReader.canReadWithoutPrompt(partitionAllowed: true, trusted: true, unlocked: true))
        #expect(!ClaudeKeychainReader.canReadWithoutPrompt(partitionAllowed: false, trusted: true, unlocked: true))
        #expect(!ClaudeKeychainReader.canReadWithoutPrompt(partitionAllowed: true, trusted: false, unlocked: true))
        #expect(!ClaudeKeychainReader.canReadWithoutPrompt(partitionAllowed: true, trusted: true, unlocked: false))
    }

    @Test("A test executable partition does not permit security even after Always Allow")
    func partitionRestrictions() throws {
        func encoded(_ values: [String]) throws -> String {
            try PropertyListSerialization.data(fromPropertyList: ["Partitions": values], format: .xml, options: 0)
                .map { String(format: "%02x", $0) }.joined()
        }
        #expect(ClaudeKeychainReader.allowsSecurityPartition(try encoded(["apple-tool:"])))
        #expect(!ClaudeKeychainReader.allowsSecurityPartition(try encoded(["cdhash:test-executable"])))
        for value in [nil, "", "0", "zz", "00"] {
            #expect(!ClaudeKeychainReader.allowsSecurityPartition(value))
        }
    }
}

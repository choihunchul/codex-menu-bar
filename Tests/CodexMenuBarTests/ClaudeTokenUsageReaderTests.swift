import Foundation
import Testing
@testable import CodexMenuBar

@Suite("Claude local token usage")
struct ClaudeTokenUsageReaderTests {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }

    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    private func record(_ id: String, at timestamp: String, input: Int, output: Int = 0,
                        creation: Int = 0, cached: Int = 0) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "type": "assistant", "uuid": UUID().uuidString, "timestamp": timestamp,
            "message": ["id": id, "model": "claude-sonnet", "stop_reason": "end_turn",
                        "usage": ["input_tokens": input, "output_tokens": output,
                                  "cache_creation_input_tokens": creation, "cache_read_input_tokens": cached,
                                  "cache_creation": ["ephemeral_1h_input_tokens": creation]]]
        ])
    }

    @Test("Counts per-request tokens once across streaming records, copied logs, symlinks and subagents")
    func localTotalsAndDeduplication() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let projects = home.appendingPathComponent(".claude/projects")
        let project = projects.appendingPathComponent("test")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let records = [
            try record("old", at: "2026-10-11T12:00:00Z", input: 999),
            try record("monday", at: "2026-10-12T08:00:00Z", input: 100),
            try record("yesterday", at: "2026-10-14T23:00:00Z", input: 20),
            try record("stream", at: "2026-10-15T09:00:00Z", input: 10, output: 1, creation: 20, cached: 30),
            try record("stream", at: "2026-10-15T09:00:01Z", input: 10, output: 5, creation: 20, cached: 30),
            try record("future", at: "2026-10-16T09:00:00Z", input: 999)
        ]
        var transcript = Data()
        for record in records { transcript.append(record); transcript.append(10) }
        try transcript.write(to: project.appendingPathComponent("session.jsonl"))
        try transcript.write(to: project.appendingPathComponent("copied.jsonl"))
        let agents = project.appendingPathComponent("session/subagents")
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try record("agent", at: "2026-10-15T09:30:00Z", input: 100, output: 20)
            .write(to: agents.appendingPathComponent("agent.jsonl"))
        let profile = home.appendingPathComponent("Library/Application Support/orca/claude-profiles/\(UUID().uuidString)/home")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: profile.appendingPathComponent("projects"), withDestinationURL: projects)
        let reader = ClaudeTokenUsageReader(home: home)
        let now = date("2026-10-15T10:00:00Z")
        for _ in 0..<2 {
            let snapshot = try #require(reader.readLatest(now: now, calendar: calendar))
            #expect(snapshot.hasLogs)
            #expect(snapshot.summary.weekTotal == 305)
            #expect(snapshot.summary.todayTotal == 185)
            #expect(snapshot.summary.fiveHourTotal == 185)
            #expect(snapshot.summary.buckets.reduce(0, +) == 185)
        }
    }

    @Test("Picks up appended partial lines and replaces truncated files without preserving old counts")
    func appendAndTruncation() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let project = home.appendingPathComponent(".claude/projects/test")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let file = project.appendingPathComponent("session.jsonl")
        let data = try record("first", at: "2026-10-15T09:00:00Z", input: 10)
        let split = data.count / 2
        try data.prefix(split).write(to: file)
        let reader = ClaudeTokenUsageReader(home: home)
        let now = date("2026-10-15T10:00:00Z")
        #expect(reader.readLatest(now: now, calendar: calendar)?.summary.todayTotal == 0)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: data.suffix(from: split))
        try handle.write(contentsOf: Data([10]))
        try handle.close()
        #expect(reader.readLatest(now: now, calendar: calendar)?.summary.todayTotal == 10)
        try Data().write(to: file)
        #expect(reader.readLatest(now: now, calendar: calendar)?.summary.todayTotal == 0)
        reader.setSuspended(true)
        #expect(reader.readLatest(now: now, calendar: calendar) == nil)
    }

    @Test("Rejects incomplete placeholders and malformed or synthetic records")
    func invalidRecords() {
        for json in [
            #"{"type":"user","timestamp":"2026-10-15T09:00:00Z"}"#,
            #"{"type":"assistant","timestamp":"2026-10-15T09:00:00Z","message":{"id":"a","usage":{"input_tokens":10}}}"#,
            #"{"type":"assistant","timestamp":"bad","message":{"id":"a","usage":{"output_tokens":10}}}"#,
            #"{"type":"assistant","timestamp":"2026-10-15T09:00:00Z","message":{"id":"a","model":"<synthetic>","usage":{"output_tokens":10}}}"#,
            #"{"type":"assistant","timestamp":"2026-10-15T09:00:00Z","message":{"id":"a","usage":{"output_tokens":-1}}}"#
        ] {
            #expect(ClaudeTokenUsageReader.parseRecord(Data(json.utf8)) == nil)
        }
    }
}

import Foundation

struct ClaudeTokenUsageSnapshot {
    var summary: TokenUsageSummary
    var hasLogs: Bool
    static let empty = ClaudeTokenUsageSnapshot(summary: .empty, hasLogs: false)
}

/// Local message usage is per request, unlike Codex's cumulative session counters.
/// Replayed transcripts and streaming snapshots must count each request only once.
final class ClaudeTokenUsageReader: @unchecked Sendable {
    struct Entry {
        var id: String
        var timestamp: TimeInterval
        var counts: [Int]

        var total: Int? {
            var total = 0
            for count in counts {
                let (value, overflow) = total.addingReportingOverflow(count)
                guard !overflow else { return nil }
                total = value
            }
            return total
        }
    }

    private struct FileCache {
        var offset: UInt64 = 0
        var modifiedAt: Date?
        var trailing = Data()
        var entries: [String: Entry] = [:]
    }

    private let home: URL
    private let configDirectory: URL?
    private let scanLock = NSLock()
    private let stateLock = NSLock()
    private var suspended = false
    private var cache: [URL: FileCache] = [:]

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, configDirectory: URL? = nil) {
        self.home = home
        self.configDirectory = configDirectory ?? ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath) }
    }

    func setSuspended(_ value: Bool) {
        stateLock.lock()
        suspended = value
        stateLock.unlock()
    }

    private var isSuspended: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return suspended
    }

    func readLatest(now: Date = Date(), calendar: Calendar = .current) -> ClaudeTokenUsageSnapshot? {
        scanLock.lock()
        defer { scanLock.unlock() }
        guard !isSuspended else { return nil }
        var roots = [configDirectory ?? home.appendingPathComponent(".claude")]
        if configDirectory == nil {
            let profiles = home.appendingPathComponent("Library/Application Support/orca/claude-profiles")
            for account in (try? FileManager.default.contentsOfDirectory(at: profiles, includingPropertiesForKeys: nil)) ?? [] {
                guard UUID(uuidString: account.lastPathComponent) != nil else { continue }
                roots.append(account.appendingPathComponent("home"))
            }
        }
        var files = Set<URL>()
        for root in roots {
            let projects = root.appendingPathComponent("projects").resolvingSymlinksInPath()
            guard let enumerator = FileManager.default.enumerator(at: projects,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]) else { continue }
            for case let file as URL in enumerator {
                guard !isSuspended else { return nil }
                if file.pathExtension == "jsonl" { files.insert(file.resolvingSymlinksInPath()) }
            }
        }
        var weekCalendar = calendar
        weekCalendar.firstWeekday = 2
        weekCalendar.minimumDaysInFirstWeek = 1
        let start = weekCalendar.dateInterval(of: .weekOfYear, for: now)?.start ?? calendar.startOfDay(for: now)
        let cutoff = min(start.timeIntervalSince1970, now.timeIntervalSince1970 - 18_000)
        cache = cache.filter { files.contains($0.key) }
        for file in files {
            guard !isSuspended else { return nil }
            guard let info = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = info.fileSize else { continue }
            var entry = cache[file] ?? FileCache()
            if UInt64(size) < entry.offset || (UInt64(size) == entry.offset && entry.modifiedAt != info.contentModificationDate) {
                entry = FileCache()
            }
            if UInt64(size) > entry.offset, let handle = try? FileHandle(forReadingFrom: file) {
                defer { try? handle.close() }
                do {
                    try handle.seek(toOffset: entry.offset)
                    while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
                        guard !isSuspended else { return nil }
                        entry.offset += UInt64(chunk.count)
                        entry.trailing.append(chunk)
                        var consumed = entry.trailing.startIndex
                        while let newline = entry.trailing[consumed...].firstIndex(of: 10) {
                            if let record = Self.parseRecord(Data(entry.trailing[consumed..<newline])), record.timestamp >= cutoff {
                                Self.merge(record, into: &entry.entries)
                            }
                            consumed = entry.trailing.index(after: newline)
                        }
                        entry.trailing = Data(entry.trailing[consumed...])
                        // Ignore an oversized non-JSON line rather than retaining arbitrary transcript content.
                        if entry.trailing.count > 8_388_608 { entry.trailing.removeAll() }
                    }
                    if let record = Self.parseRecord(entry.trailing), record.timestamp >= cutoff {
                        Self.merge(record, into: &entry.entries)
                    }
                    entry.modifiedAt = info.contentModificationDate
                } catch { continue }
            }
            entry.entries = entry.entries.filter { $0.value.timestamp >= cutoff }
            cache[file] = entry
        }
        let entries = cache.values.flatMap { Array($0.entries.values) }
        return ClaudeTokenUsageSnapshot(summary: Self.summarize(entries, now: now, calendar: calendar), hasLogs: !files.isEmpty)
    }

    static func merge(_ entry: Entry, into entries: inout [String: Entry]) {
        if let previous = entries[entry.id] {
            entries[entry.id] = Entry(id: entry.id, timestamp: max(previous.timestamp, entry.timestamp),
                                     counts: zip(previous.counts, entry.counts).map { max($0, $1) })
        } else { entries[entry.id] = entry }
    }

    static func summarize(_ entries: [Entry], now: Date, calendar: Calendar) -> TokenUsageSummary {
        var unique: [String: Entry] = [:]
        for entry in entries where entry.timestamp <= now.timeIntervalSince1970 {
            merge(entry, into: &unique)
        }
        let samples = unique.values.compactMap { entry -> TokenUsageSample? in
            guard let total = entry.total else { return nil }
            return TokenUsageSample(timestamp: entry.timestamp, threadID: entry.id, totalTokens: total)
        }
        return TokenUsageSummary.build(samples: samples, now: now, calendar: calendar, fiveHourBucketCount: 30)
    }

    static func parseRecord(_ data: Data) -> Entry? {
        guard let record = try? JSONDecoder().decode(Record.self, from: data), record.type == "assistant",
              let message = record.message, message.model != "<synthetic>", let usage = message.usage,
              let rawTimestamp = record.timestamp else { return nil }
        let counters = [usage.input_tokens, usage.output_tokens, usage.cache_creation_input_tokens, usage.cache_read_input_tokens]
        guard counters.contains(where: { $0 != nil }) else { return nil }
        let counts = counters.map { $0 ?? 0 }
        guard counts.allSatisfy({ $0 >= 0 }) else { return nil }
        // Discard unfinished placeholder records until output or a completed response is recorded.
        if message.stop_reason == nil && counts[0] > 0 && counts[1...].allSatisfy({ $0 == 0 }) { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let timestamp = formatter.date(from: rawTimestamp) ?? ISO8601DateFormatter().date(from: rawTimestamp) else { return nil }
        let id: String
        if let messageID = message.id, !messageID.isEmpty { id = messageID }
        else if let uuid = record.uuid, !uuid.isEmpty { id = uuid }
        else { return nil }
        return Entry(id: id, timestamp: timestamp.timeIntervalSince1970, counts: counts)
    }

    private struct Record: Decodable {
        var type: String?
        var uuid: String?
        var timestamp: String?
        var message: Message?
    }
    private struct Message: Decodable {
        var id: String?
        var model: String?
        var stop_reason: String?
        var usage: Usage?
    }
    private struct Usage: Decodable {
        var input_tokens: Int?
        var output_tokens: Int?
        var cache_creation_input_tokens: Int?
        var cache_read_input_tokens: Int?
    }
}

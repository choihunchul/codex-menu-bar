import AppKit
import Darwin
import Foundation
import SQLite3

struct TokenUsage: Decodable {
    var inputTokens: Int?
    var outputTokens: Int?
    var totalTokens: Int?
}

struct AntigravityStatusPayload: Decodable {
    var status: String?
    var detail: String?
    var updatedAt: String?
}

struct StatusPayload: Decodable {
    var status: String?
    var detail: String?
    var thread: String?
    var progress: Double?
    var updatedAt: String?
    var startedAt: String?
    var model: String?
    var contextWindow: Int?
    var tokenUsage: TokenUsage?
    var antigravity: AntigravityStatusPayload?
}

struct AppSettings: Codable {
    var autoWatchEnabled: Bool
    var antigravityWatchEnabled: Bool
    var cursorWatchEnabled: Bool
    var activeWindowSeconds: TimeInterval
    var pollIntervalSeconds: TimeInterval
    var weeklyLimitText: String?
    var fiveHourLimitText: String?
    var autoUpdateEnabled: Bool?

    static func defaults() -> AppSettings {
        AppSettings(
            autoWatchEnabled: ProcessInfo.processInfo.environment["CODEX_MENU_BAR_AUTO_WATCH"] != "0",
            antigravityWatchEnabled: ProcessInfo.processInfo.environment["CODEX_MENU_BAR_AGY_WATCH"] != "0",
            cursorWatchEnabled: ProcessInfo.processInfo.environment["CODEX_MENU_BAR_CURSOR_WATCH"] != "0",
            activeWindowSeconds: envTimeInterval("CODEX_MENU_BAR_ACTIVE_WINDOW_SECONDS", defaultValue: 4, minimum: 1),
            pollIntervalSeconds: envTimeInterval("CODEX_MENU_BAR_POLL_INTERVAL_SECONDS", defaultValue: 0.8, minimum: 0.25),
            weeklyLimitText: ProcessInfo.processInfo.environment["CODEX_MENU_BAR_WEEKLY_LIMIT"],
            fiveHourLimitText: ProcessInfo.processInfo.environment["CODEX_MENU_BAR_FIVE_HOUR_LIMIT"],
            autoUpdateEnabled: true
        )
    }

    func sanitized() -> AppSettings {
        AppSettings(
            autoWatchEnabled: autoWatchEnabled,
            antigravityWatchEnabled: antigravityWatchEnabled,
            cursorWatchEnabled: cursorWatchEnabled,
            activeWindowSeconds: max(1, activeWindowSeconds),
            pollIntervalSeconds: max(0.25, pollIntervalSeconds),
            weeklyLimitText: cleanText(weeklyLimitText),
            fiveHourLimitText: cleanText(fiveHourLimitText),
            autoUpdateEnabled: autoUpdateEnabled ?? true
        )
    }

    private func cleanText(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func envTimeInterval(
        _ name: String,
        defaultValue: TimeInterval,
        minimum: TimeInterval
    ) -> TimeInterval {
        guard
            let raw = ProcessInfo.processInfo.environment[name],
            let value = TimeInterval(raw)
        else {
            return defaultValue
        }
        return max(minimum, value)
    }
}

func codexMenuBarExecutableURL(
    bundleExecutableURL: URL?,
    processArguments: [String]
) -> URL? {
    if let bundleExecutableURL {
        return bundleExecutableURL
    }
    guard let firstArgument = processArguments.first, !firstArgument.isEmpty else {
        return nil
    }
    return URL(fileURLWithPath: NSString(string: firstArgument).expandingTildeInPath)
}

func codexMenuBarShellQuoted(_ value: String) -> String {
    "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
}

func codexMenuBarRelaunchShellCommand(executableURL: URL, delaySeconds: Double = 0.35) -> String {
    "sleep \(String(format: "%.2f", delaySeconds)); exec \(codexMenuBarShellQuoted(executableURL.path))"
}

func codexLogDate(seconds: TimeInterval, nanoseconds: Int64) -> Date {
    Date(timeIntervalSince1970: seconds + (Double(nanoseconds) / 1_000_000_000.0))
}

func codexMenuBarIsCodexApplication(bundleIdentifier: String?, localizedName: String?) -> Bool {
    let bundle = bundleIdentifier?.lowercased() ?? ""
    let name = localizedName?.lowercased() ?? ""

    if bundle.contains("codex") && !bundle.contains("codexmenubar") && !bundle.contains("codex-menu-bar") {
        return true
    }
    if name.contains("codex") && !name.contains("codex menu bar") && !name.contains("codexmenubar") {
        return true
    }
    if bundle.contains("com.todesktop.230313mzl4w4u92") || bundle.contains("cursor") {
        return true
    }
    if name.contains("cursor") {
        return true
    }
    return false
}

func codexMenuBarStatusCanBeAcknowledged(_ kind: CodexStatusKind) -> Bool {
    return false
}

func codexMenuBarAttentionStatusIsAcknowledged(statusAt: Date?, acknowledgedAt: Date?) -> Bool {
    guard let statusAt, let acknowledgedAt else {
        return false
    }
    return statusAt <= acknowledgedAt
}

func codexMenuBarShouldShowRecentCompletion(
    status: CodexStatusKind,
    referenceDate: Date?,
    acknowledgedAt: Date?,
    now: Date = Date()
) -> Bool {
    return false
}

struct LimitBucket {
    var usedPercent: Double
    var windowMinutes: Double?
    var resetAt: TimeInterval?

    var remainingPercent: Double {
        min(max(100.0 - usedPercent, 0.0), 100.0)
    }
}

struct NamedLimitBucket {
    var name: String
    var bucket: LimitBucket
}

struct LimitState {
    var planType: String?
    var primary: LimitBucket?
    var secondary: LimitBucket?
    var additionalLimits: [NamedLimitBucket]
    var resetCreditsAvailableCount: Int? = nil
    var observedAt: Date
    var source: String

    static let empty = LimitState(
        planType: nil,
        primary: nil,
        secondary: nil,
        additionalLimits: [],
        observedAt: Date(),
        source: "none"
    )
}

private struct EventPayload: Decodable {
    var type: String
    var plan_type: String?
    var rate_limits: RatePayload?
    var additional_rate_limits: [AdditionalRateLimitPayload]?
}

private struct AuthPayload: Decodable {
    var tokens: AuthTokens?
}

private struct AuthTokens: Decodable {
    var access_token: String?
}

private struct UsagePayload: Decodable {
    var plan_type: String?
    var rate_limit: RatePayload?
    var additional_rate_limits: [AdditionalRateLimitPayload]?
    var rate_limit_reset_credits: ResetCreditsPayload?
}

private struct ResetCreditsPayload: Decodable {
    var available_count: Int?
}

private struct AdditionalRateLimitPayload: Decodable {
    var limit_name: String?
    var rate_limit: RatePayload?
}

private struct RatePayload: Decodable {
    var primary: BucketPayload?
    var secondary: BucketPayload?
    var primary_window: BucketPayload?
    var secondary_window: BucketPayload?
}

private struct BucketPayload: Decodable {
    var used_percent: Double?
    var window_minutes: Double?
    var limit_window_seconds: Double?
    var reset_after_seconds: Double?
    var reset_at: Double?

    func toBucket() -> LimitBucket? {
        guard let used = used_percent else {
            return nil
        }
        let minutes = window_minutes ?? limit_window_seconds.map { $0 / 60.0 }
        let reset = reset_at ?? reset_after_seconds.map { Date().timeIntervalSince1970 + $0 }
        return LimitBucket(usedPercent: used, windowMinutes: minutes, resetAt: reset)
    }
}

final class URLResultBox: @unchecked Sendable {
    var data: Data?
    var response: URLResponse?
}

final class LimitStateReader: @unchecked Sendable {
    private let logsPath: URL
    private let authPath: URL
    private let modelsCacheFile: URL
    private let liveUsageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    private let decoder = JSONDecoder()

    // Thread-safe Cache Storage
    private let lock = NSLock()
    private var cachedRuntimeSignalSnapshot: CodexRuntimeSignalSnapshot?
    private var runtimeSignalLastRowID: Int64?
    private var runtimeSignalInitialized = false
    private(set) var runtimeSignalRowsReadForLastRefresh = 0
    private var cachedTokenUsageStatsDate: Date?
    private var cachedTokenUsageStats: TokenUsageSummary?
    private var cachedModelNameDate: Date?
    private var cachedModelName: String?
    private var cachedLatestLogStateDate: Date?
    private var cachedLatestLogState: LimitState?

    init(codexHome: URL) {
        logsPath = codexHome.appendingPathComponent("logs_2.sqlite")
        authPath = codexHome.appendingPathComponent("auth.json")
        modelsCacheFile = codexHome.appendingPathComponent("models_cache.json")
    }

    func getLogsModificationDate() -> Date? {
        guard let values = try? logsPath.resourceValues(forKeys: [.contentModificationDateKey]) else {
            return nil
        }
        return values.contentModificationDate
    }

    func readLatest() -> LimitState {
        if let live = readLiveUsage() {
            return live
        }
        return readLatestLog()
    }

    static func decodeLiveUsageState(from data: Data, observedAt: Date = Date()) -> LimitState? {
        guard let payload = try? JSONDecoder().decode(UsagePayload.self, from: data) else {
            return nil
        }
        let buckets = normalizedLimitBuckets(payload.rate_limit)
        return LimitState(
            planType: payload.plan_type,
            primary: buckets.fiveHour,
            secondary: buckets.weekly,
            additionalLimits: normalizedAdditionalLimits(payload.additional_rate_limits),
            resetCreditsAvailableCount: payload.rate_limit_reset_credits?.available_count,
            observedAt: observedAt,
            source: "live"
        )
    }

    private static func normalizedLimitBuckets(
        _ payload: RatePayload?
    ) -> (fiveHour: LimitBucket?, weekly: LimitBucket?) {
        let first = (payload?.primary ?? payload?.primary_window)?.toBucket()
        let second = (payload?.secondary ?? payload?.secondary_window)?.toBucket()
        let weeklyThresholdMinutes = 24.0 * 60.0

        if let first, first.windowMinutes.map({ $0 >= weeklyThresholdMinutes }) == true {
            if let second, second.windowMinutes.map({ $0 < weeklyThresholdMinutes }) == true {
                return (second, first)
            }
            if second == nil {
                return (nil, first)
            }
        }

        return (first, second)
    }

    private static func normalizedAdditionalLimits(
        _ payloads: [AdditionalRateLimitPayload]?
    ) -> [NamedLimitBucket] {
        (payloads ?? []).flatMap { payload in
            let name = payload.limit_name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = name.flatMap { $0.isEmpty ? nil : $0 } ?? "Additional limit"
            let buckets = normalizedLimitBuckets(payload.rate_limit)
            var result: [NamedLimitBucket] = []
            if let fiveHour = buckets.fiveHour {
                result.append(NamedLimitBucket(name: "\(displayName) 5h", bucket: fiveHour))
            }
            if let weekly = buckets.weekly {
                result.append(NamedLimitBucket(name: "\(displayName) weekly", bucket: weekly))
            }
            return result
        }
    }

    func readCurrentModelName() -> String? {
        let modDate = getLogsModificationDate()
        lock.lock()
        if let cachedDate = cachedModelNameDate, let cached = cachedModelName, modDate == cachedDate {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard FileManager.default.fileExists(atPath: logsPath.path) else {
            return nil
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(logsPath.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else {
            return nil
        }
        defer { sqlite3_close(db) }

        let sql = """
        SELECT feedback_log_body
        FROM logs
        WHERE feedback_log_body LIKE '%model=%'
        ORDER BY ts DESC, ts_nanos DESC, id DESC
        LIMIT 1
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return nil
        }
        defer { sqlite3_finalize(statement) }

        guard sqlite3_step(statement) == SQLITE_ROW,
              let cText = sqlite3_column_text(statement, 0) else {
            return nil
        }

        let body = String(cString: cText)
        let result = parseModelName(from: body)

        lock.lock()
        cachedModelNameDate = modDate
        cachedModelName = result
        lock.unlock()

        return result
    }

    func readCurrentContextWindow(for modelName: String?) -> Int? {
        guard let modelName, let cacheData = try? Data(contentsOf: modelsCacheFile) else {
            return nil
        }
        return contextWindow(forModelNamed: modelName, cacheData: cacheData)
    }

    func readTokenUsageStats() -> TokenUsageSummary {
        let modDate = getLogsModificationDate()
        lock.lock()
        if let cachedDate = cachedTokenUsageStatsDate, let cached = cachedTokenUsageStats, modDate == cachedDate {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard FileManager.default.fileExists(atPath: logsPath.path) else {
            return .empty
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(logsPath.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else {
            return .empty
        }
        defer { sqlite3_close(db) }

        var samples: [TokenUsageSample] = []

        let sql = """
        SELECT ts, feedback_log_body
        FROM logs
        WHERE feedback_log_body LIKE '%post sampling token usage%'
          AND feedback_log_body LIKE '%total_usage_tokens=%'
        ORDER BY ts ASC, ts_nanos ASC, id ASC
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return .empty
        }
        defer { sqlite3_finalize(statement) }

        while sqlite3_step(statement) == SQLITE_ROW {
            let ts = sqlite3_column_double(statement, 0)
            guard let cText = sqlite3_column_text(statement, 1) else {
                continue
            }
            let body = String(cString: cText)
            guard let sample = parseTokenUsageSample(timestamp: ts, body: body) else {
                continue
            }
            samples.append(sample)
        }

        let result = TokenUsageSummary.build(
            samples: samples,
            now: Date(),
            calendar: Calendar.current,
            fiveHourBucketCount: 30
        )

        lock.lock()
        cachedTokenUsageStatsDate = modDate
        cachedTokenUsageStats = result
        lock.unlock()

        return result
    }

    func readRuntimeSignalSnapshot() -> CodexRuntimeSignalSnapshot? {
        guard FileManager.default.fileExists(atPath: logsPath.path) else {
            return nil
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(logsPath.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else {
            return nil
        }
        defer { sqlite3_close(db) }

        var maximumRowIDStatement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COALESCE(MAX(id), 0) FROM logs", -1, &maximumRowIDStatement, nil) == SQLITE_OK,
              let maximumRowIDStatement else {
            return nil
        }
        defer { sqlite3_finalize(maximumRowIDStatement) }
        guard sqlite3_step(maximumRowIDStatement) == SQLITE_ROW else {
            return nil
        }
        let maximumRowID = sqlite3_column_int64(maximumRowIDStatement, 0)

        lock.lock()
        var lastRowID = runtimeSignalLastRowID
        var snapshot = cachedRuntimeSignalSnapshot ?? CodexRuntimeSignalSnapshot(
            runningAt: nil,
            approvalAt: nil,
            completedAt: nil,
            waitingAt: nil,
            messageAt: nil,
            errorAt: nil
        )
        var isInitialized = runtimeSignalInitialized
        lock.unlock()

        if isInitialized, maximumRowID < (lastRowID ?? 0) {
            lastRowID = nil
            isInitialized = false
            snapshot = CodexRuntimeSignalSnapshot(
                runningAt: nil,
                approvalAt: nil,
                completedAt: nil,
                waitingAt: nil,
                messageAt: nil,
                errorAt: nil
            )
        }

        let sql: String
        if isInitialized {
            sql = """
            SELECT id, ts, ts_nanos, feedback_log_body
            FROM logs
            WHERE id > ?
            ORDER BY id ASC
            """
        } else {
            sql = """
            SELECT id, ts, ts_nanos, feedback_log_body
            FROM logs
            ORDER BY id DESC
            LIMIT 500
            """
        }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return nil
        }
        defer { sqlite3_finalize(statement) }
        if isInitialized {
            sqlite3_bind_int64(statement, 1, lastRowID ?? 0)
        }

        var rowsRead = 0
        var newestRowID = lastRowID ?? 0

        while sqlite3_step(statement) == SQLITE_ROW {
            let rowID = sqlite3_column_int64(statement, 0)
            let ts = sqlite3_column_double(statement, 1)
            let tsNanos = sqlite3_column_int64(statement, 2)
            let date = codexLogDate(seconds: ts, nanoseconds: tsNanos)
            rowsRead += 1
            newestRowID = max(newestRowID, rowID)
            guard let cText = sqlite3_column_text(statement, 3) else {
                continue
            }
            let body = String(cString: cText)

            codexRecordRuntimeSignal(from: body, at: date, into: &snapshot)
        }

        let result = (snapshot.runningAt != nil || snapshot.approvalAt != nil || snapshot.completedAt != nil || snapshot.waitingAt != nil || snapshot.messageAt != nil || snapshot.errorAt != nil) ? snapshot : nil

        lock.lock()
        cachedRuntimeSignalSnapshot = result
        runtimeSignalLastRowID = max(newestRowID, maximumRowID)
        runtimeSignalInitialized = true
        runtimeSignalRowsReadForLastRefresh = rowsRead
        lock.unlock()

        return result
    }

    func codexRecordRuntimeSignal(from body: String, at date: Date, into snapshot: inout CodexRuntimeSignalSnapshot) {
        if (body.contains("\"status\":\"in_progress\"")
            || body.contains("response.created")
            || body.contains("response.output_item.added"))
        {
            codexRecordLatest(date, into: &snapshot.runningAt)
        }
        if (body.contains("\"status\":\"completed\"")
            || body.contains("response.completed")
            || body.contains("response.output_item.done"))
        {
            codexRecordLatest(date, into: &snapshot.completedAt)
        }
        if (body.contains("approval_required")
            || body.contains("awaiting approval")
            || body.contains("waiting for input"))
        {
            codexRecordLatest(date, into: &snapshot.approvalAt)
        }
        if body.contains("new message") {
            codexRecordLatest(date, into: &snapshot.messageAt)
        }
        if (body.contains("\"status\":\"failed\"")
            || body.contains("\"status\":\"error\"")
            || body.contains("failed"))
        {
            codexRecordLatest(date, into: &snapshot.errorAt)
        }
        if body.contains("waiting") {
            codexRecordLatest(date, into: &snapshot.waitingAt)
        }
    }

    private func codexRecordLatest(_ date: Date, into recordedDate: inout Date?) {
        if recordedDate.map({ date > $0 }) ?? true {
            recordedDate = date
        }
    }

    private func readLiveUsage() -> LimitState? {
        guard let token = readAccessToken() else {
            return nil
        }
        var request = URLRequest(url: liveUsageURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 6.0
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let semaphore = DispatchSemaphore(value: 0)
        let result = URLResultBox()

        URLSession.shared.dataTask(with: request) { data, response, _ in
            result.data = data
            result.response = response
            semaphore.signal()
        }.resume()

        guard
            semaphore.wait(timeout: .now() + 7.0) == .success,
            let http = result.response as? HTTPURLResponse,
            (200..<300).contains(http.statusCode),
            let data = result.data,
            let state = Self.decodeLiveUsageState(from: data)
        else {
            return nil
        }

        return state
    }

    private func readAccessToken() -> String? {
        guard
            let data = try? Data(contentsOf: authPath),
            let payload = try? decoder.decode(AuthPayload.self, from: data),
            let token = payload.tokens?.access_token,
            !token.isEmpty
        else {
            return nil
        }
        return token
    }

    private func readLatestLog() -> LimitState {
        let modDate = getLogsModificationDate()
        lock.lock()
        if let cachedDate = cachedLatestLogStateDate, let cached = cachedLatestLogState, modDate == cachedDate {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard FileManager.default.fileExists(atPath: logsPath.path) else {
            return .empty
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(logsPath.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else {
            return .empty
        }
        defer { sqlite3_close(db) }

        let sql = """
        SELECT feedback_log_body
        FROM logs
        WHERE feedback_log_body LIKE '%"type":"codex.rate_limits"%'
        ORDER BY ts DESC, ts_nanos DESC, id DESC
        LIMIT 1
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return .empty
        }
        defer { sqlite3_finalize(statement) }

        guard sqlite3_step(statement) == SQLITE_ROW,
              let cText = sqlite3_column_text(statement, 0) else {
            return .empty
        }

        let body = String(cString: cText)
        guard
            let json = extractRateLimitJSON(from: body),
            let data = json.data(using: .utf8),
            let payload = try? decoder.decode(EventPayload.self, from: data)
        else {
            return .empty
        }

        let buckets = Self.normalizedLimitBuckets(payload.rate_limits)
        let result = LimitState(
            planType: payload.plan_type,
            primary: buckets.fiveHour,
            secondary: buckets.weekly,
            additionalLimits: Self.normalizedAdditionalLimits(payload.additional_rate_limits),
            observedAt: Date(),
            source: "cached"
        )

        lock.lock()
        cachedLatestLogStateDate = modDate
        cachedLatestLogState = result
        lock.unlock()

        return result
    }

    private func extractRateLimitJSON(from body: String) -> String? {
        guard let start = body.range(of: "{\"type\":\"codex.rate_limits\"")?.lowerBound else {
            return nil
        }

        var depth = 0
        var inString = false
        var escaping = false
        var index = start

        while index < body.endIndex {
            let char = body[index]
            if inString {
                if escaping {
                    escaping = false
                } else if char == "\\" {
                    escaping = true
                } else if char == "\"" {
                    inString = false
                }
            } else {
                if char == "\"" {
                    inString = true
                } else if char == "{" {
                    depth += 1
                } else if char == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(body[start...index])
                    }
                }
            }
            index = body.index(after: index)
        }
        return nil
    }

    private func parseTokenUsageSample(timestamp: TimeInterval, body: String) -> TokenUsageSample? {
        guard
            body.contains(":run_turn: post sampling token usage"),
            !body.hasPrefix("Received message "),
            !body.contains("function_call_arguments"),
            let threadID = valueAfter("thread.id=", in: body),
            let totalRaw = valueAfter("total_usage_tokens=", in: body),
            let totalTokens = Int(totalRaw)
        else {
            return nil
        }

        return TokenUsageSample(
            timestamp: timestamp,
            threadID: threadID,
            totalTokens: totalTokens
        )
    }

    private func valueAfter(_ marker: String, in body: String) -> String? {
        guard let range = body.range(of: marker) else {
            return nil
        }

        var value = ""
        var index = range.upperBound
        while index < body.endIndex {
            let char = body[index]
            if char.isWhitespace || char == "}" || char == "," {
                break
            }
            value.append(char)
            index = body.index(after: index)
        }

        return value.isEmpty ? nil : value
    }
}

private final class UsageSummaryCardView: NSView {
    // MARK: - Tab state
    private enum Tab: Int {
        case codex = 0
        case cursor = 1
        case antigravity = 2
        case claude = 3
    }
    private var selectedTab: Tab = .codex
    private var activeTabs: [Tab] = [.codex, .cursor, .antigravity, .claude]

    // MARK: - Container
    private let surfaceView = NSView(frame: .zero)
    private let tabControl = NSSegmentedControl()

    // MARK: - Codex panel
    private let codexPanel = NSView(frame: .zero)
    private let titleLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 15, weight: .semibold), color: .labelColor)
    private let elapsedLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 13, weight: .medium), color: .labelColor)
    private let tokensLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 13, weight: .medium), color: .labelColor)
    private let contextWindowLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 11, weight: .regular), color: .secondaryLabelColor)
    private let graphCaptionLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 11, weight: .regular), color: .secondaryLabelColor)
    private let graphView = TokenUsageGraphView()
    private let fiveHourLimitView = LimitUsageBarView()
    private let weeklyLimitView = LimitUsageBarView()
    private var additionalLimitViews: [LimitUsageBarView] = []
    private let todayUsageView = UsageMetricBlockView()
    private let weekUsageView = UsageMetricBlockView()

    // MARK: - Cursor panel
    private let cursorPanel = NSView(frame: .zero)
    private let cursorTitleLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 15, weight: .semibold), color: .labelColor)
    private let cursorStatusLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 13, weight: .medium), color: .labelColor)
    private let cursorLastActivityLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 13, weight: .medium), color: .secondaryLabelColor)
    private let cursorAPILimitView = LimitUsageBarView()
    private let cursorTotalLimitView = LimitUsageBarView()
    private let cursorSpendLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 13, weight: .regular), color: .labelColor)
    private let cursorTokensLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 13, weight: .regular), color: .labelColor)

    // MARK: - Claude panel
    private let claudePanel = NSView(frame: .zero)
    private let claudeTitleLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 15, weight: .semibold), color: .labelColor)
    private let claudeUpdatedLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
    private let claudeMessageLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
    private let claudeSpendLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
    private let claudeAPICostLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
    private let claudeRefreshButton = NSButton(title: "Refresh", target: nil, action: nil)
    private let claudeTokensLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 13, weight: .medium), color: .labelColor)
    private let claudeGraphCaptionLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
    private let claudeGraphView = TokenUsageGraphView()
    private let claudeTodayUsageView = UsageMetricBlockView()
    private let claudeWeekUsageView = UsageMetricBlockView()
    private var claudeLimitViews: [LimitUsageBarView] = []
    var onClaudeRefresh: (() -> Void)?

    // MARK: - Antigravity panel
    private let agPanel = NSView(frame: .zero)
    private let agTitleLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 15, weight: .semibold), color: .labelColor)
    private let agStatusLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 13, weight: .medium), color: .labelColor)
    private let agLastActivityLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 13, weight: .medium), color: .secondaryLabelColor)
    private let agActiveConvLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 13, weight: .regular), color: .labelColor)
    private let agTotalConvLabel = UsageSummaryCardView.makeLabel(font: .systemFont(ofSize: 11, weight: .regular), color: .secondaryLabelColor)
    private let agActivityBar = LimitUsageBarView()
    private var agLimitViews: [LimitUsageBarView] = []
    private var agResetLabels: [NSTextField] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: 520, height: 268))
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        surfaceView.wantsLayer = true
        surfaceView.layer?.cornerRadius = 12
        surfaceView.layer?.borderWidth = 1
        surfaceView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        surfaceView.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.96).cgColor

        // Tab control
        tabControl.segmentCount = 4
        tabControl.setLabel("Codex", forSegment: 0)
        tabControl.setLabel("Cursor", forSegment: 1)
        tabControl.setLabel("AGY", forSegment: 2)
        tabControl.setLabel("Claude", forSegment: 3)
        tabControl.selectedSegment = 0
        tabControl.segmentStyle = .rounded
        tabControl.controlSize = .small
        tabControl.target = self
        tabControl.action = #selector(tabChanged(_:))

        // Codex panel setup
        titleLabel.stringValue = "Token Usage"
        elapsedLabel.stringValue = "Elapsed: -"
        tokensLabel.stringValue = "Tokens: -"
        contextWindowLabel.stringValue = ""
        graphCaptionLabel.stringValue = "5-hour token graph"

        codexPanel.addSubview(titleLabel)
        codexPanel.addSubview(contextWindowLabel)
        codexPanel.addSubview(elapsedLabel)
        codexPanel.addSubview(tokensLabel)
        codexPanel.addSubview(graphCaptionLabel)
        codexPanel.addSubview(graphView)
        codexPanel.addSubview(fiveHourLimitView)
        codexPanel.addSubview(weeklyLimitView)
        codexPanel.addSubview(todayUsageView)
        codexPanel.addSubview(weekUsageView)

        // Cursor panel setup
        cursorTitleLabel.stringValue = "Cursor Usage"
        cursorStatusLabel.stringValue = "Status: idle"
        cursorLastActivityLabel.stringValue = "Last activity: -"
        cursorSpendLabel.stringValue = "Spend: -"
        cursorTokensLabel.stringValue = "Tokens: -"

        cursorPanel.addSubview(cursorTitleLabel)
        cursorPanel.addSubview(cursorStatusLabel)
        cursorPanel.addSubview(cursorLastActivityLabel)
        cursorPanel.addSubview(cursorSpendLabel)
        cursorPanel.addSubview(cursorTokensLabel)
        cursorPanel.addSubview(cursorAPILimitView)
        cursorPanel.addSubview(cursorTotalLimitView)
        cursorPanel.isHidden = true

        // AGY panel setup
        agTitleLabel.stringValue = "Antigravity"
        agStatusLabel.stringValue = "Status: idle"
        agLastActivityLabel.stringValue = "Last activity: -"
        agActiveConvLabel.stringValue = "Active conversations: -"
        agTotalConvLabel.stringValue = "Total conversations: -"

        agPanel.addSubview(agTitleLabel)
        agPanel.addSubview(agStatusLabel)
        agPanel.addSubview(agLastActivityLabel)
        agPanel.addSubview(agActiveConvLabel)
        agPanel.addSubview(agTotalConvLabel)
        agPanel.addSubview(agActivityBar)
        agPanel.isHidden = true

        claudeTitleLabel.stringValue = "Claude Usage"
        claudeMessageLabel.maximumNumberOfLines = 2
        claudeMessageLabel.lineBreakMode = .byWordWrapping
        claudeRefreshButton.controlSize = .small
        claudeRefreshButton.bezelStyle = .rounded
        claudeRefreshButton.target = self
        claudeRefreshButton.action = #selector(refreshClaudeClicked(_:))
        [claudeTitleLabel, claudeUpdatedLabel, claudeMessageLabel, claudeSpendLabel, claudeAPICostLabel, claudeRefreshButton].forEach {
            claudePanel.addSubview($0)
        }
        [claudeTokensLabel, claudeGraphCaptionLabel, claudeGraphView, claudeTodayUsageView, claudeWeekUsageView].forEach {
            claudePanel.addSubview($0)
        }
        claudeTokensLabel.toolTip = "Local Claude Code sessions on this Mac, across accounts. Includes input, output, cache creation, and cache reads."
        claudeGraphCaptionLabel.toolTip = "Each bar covers ten minutes. This is local token usage, not account-wide quota consumption."
        claudePanel.isHidden = true

        addSubview(surfaceView)
        surfaceView.addSubview(tabControl)
        surfaceView.addSubview(codexPanel)
        surfaceView.addSubview(cursorPanel)
        surfaceView.addSubview(agPanel)
        surfaceView.addSubview(claudePanel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func tabChanged(_ sender: NSSegmentedControl) {
        let index = sender.selectedSegment
        if index >= 0 && index < activeTabs.count {
            selectedTab = activeTabs[index]
        } else {
            selectedTab = .codex
        }
        
        let cursorEnabled = activeTabs.contains(.cursor)
        let antigravityEnabled = activeTabs.contains(.antigravity)
        
        codexPanel.isHidden = selectedTab != .codex
        cursorPanel.isHidden = selectedTab != .cursor || !cursorEnabled
        agPanel.isHidden = selectedTab != .antigravity || !antigravityEnabled
        claudePanel.isHidden = selectedTab != .claude
        needsLayout = true
    }

    func configureTabs(antigravityEnabled: Bool, cursorEnabled: Bool) {
        var segments: [(String, Tab)] = [("Codex", .codex)]
        if cursorEnabled {
            segments.append(("Cursor", .cursor))
        }
        if antigravityEnabled {
            segments.append(("AGY", .antigravity))
        }
        
        segments.append(("Claude", .claude))
        self.activeTabs = segments.map { $0.1 }
        
        tabControl.segmentCount = segments.count
        for (index, (label, _)) in segments.enumerated() {
            tabControl.setLabel(label, forSegment: index)
        }
        
        if !activeTabs.contains(selectedTab) {
            selectedTab = .codex
        }
        
        if let newIndex = activeTabs.firstIndex(of: selectedTab) {
            tabControl.selectedSegment = newIndex
        } else {
            tabControl.selectedSegment = 0
            selectedTab = .codex
        }
        
        codexPanel.isHidden = selectedTab != .codex
        cursorPanel.isHidden = selectedTab != .cursor || !cursorEnabled
        agPanel.isHidden = selectedTab != .antigravity || !antigravityEnabled
        claudePanel.isHidden = selectedTab != .claude
        
        tabControl.isHidden = (segments.count <= 1)
        
        needsLayout = true
    }

    // MARK: - Codex update

    func update(
        elapsed: String,
        tokens: String,
        buckets: [Int],
        todayTokens: Int,
        weekTokens: Int,
        fiveHourTokens: Int,
        weeklyTokens: Int,
        contextWindow: Int?
    ) {
        update(
            elapsed: elapsed,
            tokens: tokens,
            buckets: buckets,
            todayTokens: todayTokens,
            weekTokens: weekTokens,
            fiveHourTokens: fiveHourTokens,
            weeklyTokens: weeklyTokens,
            fiveHourLimit: nil,
            weeklyLimit: nil,
            additionalLimits: [],
            bucketWindowEnd: Date(),
            modelName: nil,
            contextWindow: contextWindow,
            isCompleted: false
        )
    }

    func update(
        elapsed: String,
        tokens: String,
        buckets: [Int],
        todayTokens: Int,
        weekTokens: Int,
        fiveHourTokens: Int,
        weeklyTokens: Int,
        fiveHourLimit: LimitBucket?,
        weeklyLimit: LimitBucket?,
        additionalLimits: [NamedLimitBucket],
        bucketWindowEnd: Date,
        modelName: String?,
        contextWindow: Int?,
        isCompleted: Bool
    ) {
        titleLabel.stringValue = Self.formattedCodexTitle(isCompleted: isCompleted, modelName: modelName)
        contextWindowLabel.stringValue = formatContextWindow(contextWindow).map { "Context: \($0)" } ?? ""
        elapsedLabel.stringValue = "Elapsed: \(elapsed)"
        tokensLabel.stringValue = "Tokens: \(tokens)"
        graphView.update(buckets: buckets, windowEnd: bucketWindowEnd)
        let reference = max(todayTokens, weekTokens, 1)
        todayUsageView.update(
            title: "Today",
            value: "\(formatTokenCount(todayTokens)) tokens",
            subtitle: "calendar day",
            fillRatio: Double(todayTokens) / Double(reference),
            fillColor: .systemBlue
        )
        weekUsageView.update(
            title: "This week",
            value: "\(formatTokenCount(weekTokens)) tokens",
            subtitle: "calendar week",
            fillRatio: Double(weekTokens) / Double(reference),
            fillColor: .systemGreen
        )
        fiveHourLimitView.update(
            title: "5h limit",
            bucket: fiveHourLimit,
            tokenText: formatTokenCount(fiveHourTokens),
            resetText: codexLimitResetText(fiveHourLimit)
        )
        weeklyLimitView.update(
            title: "Weekly limit",
            bucket: weeklyLimit,
            tokenText: formatTokenCount(weeklyTokens),
            resetText: codexLimitResetText(weeklyLimit)
        )
        updateAdditionalLimitViews(additionalLimits)
        needsLayout = true
        needsDisplay = true
    }

    private func updateAdditionalLimitViews(_ limits: [NamedLimitBucket]) {
        while additionalLimitViews.count < limits.count {
            let view = LimitUsageBarView()
            additionalLimitViews.append(view)
            codexPanel.addSubview(view)
        }
        while additionalLimitViews.count > limits.count {
            additionalLimitViews.removeLast().removeFromSuperview()
        }
        for (view, limit) in zip(additionalLimitViews, limits) {
            view.update(title: limit.name, bucket: limit.bucket, tokenText: nil)
        }

        updateCardSize()
    }

    // MARK: - Antigravity update

    func updateAntigravity(
        snapshot: AntigravityActivitySnapshot,
        limitState: AntigravityLimitState,
        activeWindowSeconds: TimeInterval,
        now: Date = Date()
    ) {
        let isActive = snapshot.isActive(activeWindowSeconds: activeWindowSeconds, now: now)
        let statusText: String
        let statusColor: NSColor
        if isActive {
            let count = snapshot.activeConversationCount
            statusText = "● Running (\(count) active)"
            statusColor = .systemGreen
        } else {
            statusText = "○ Idle"
            statusColor = .secondaryLabelColor
        }
        agTitleLabel.stringValue = "Antigravity"
        agStatusLabel.stringValue = "Status: \(statusText)"
        agStatusLabel.textColor = statusColor

        if let lastDate = snapshot.lastActivityDate {
            let seconds = max(0, Int(now.timeIntervalSince(lastDate)))
            agLastActivityLabel.stringValue = "Last activity: \(formatActivityAge(seconds))"
        } else {
            agLastActivityLabel.stringValue = "Last activity: -"
        }

        agActiveConvLabel.stringValue = "Active conversations: \(snapshot.activeConversationCount)"
        agTotalConvLabel.stringValue = "Total conversations: \(snapshot.totalConversationCount)"

        let limits = limitState.limits
        while agLimitViews.count < limits.count {
            let view = LimitUsageBarView()
            let label = Self.makeLabel(font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
            agLimitViews.append(view)
            agResetLabels.append(label)
            agPanel.addSubview(view)
            agPanel.addSubview(label)
        }
        while agLimitViews.count > limits.count {
            agLimitViews.removeLast().removeFromSuperview()
            agResetLabels.removeLast().removeFromSuperview()
        }
        for (index, limit) in limits.enumerated() {
            let title = limit.name.replacingOccurrences(of: "Gemini Models", with: "Gemini")
                .replacingOccurrences(of: "Claude and GPT models", with: "Claude / GPT")
            agLimitViews[index].update(title: title, bucket: limit.bucket, tokenText: nil)
            agResetLabels[index].stringValue = limit.bucket.resetAt.map {
                "Resets \(quotaResetText(Date(timeIntervalSince1970: $0), windowMinutes: limit.bucket.windowMinutes))"
            } ?? "Reset time unavailable"
        }
        let hasLimits = !limits.isEmpty
        agActiveConvLabel.isHidden = hasLimits
        agTotalConvLabel.isHidden = hasLimits
        agActivityBar.isHidden = hasLimits
        if hasLimits {
            agLastActivityLabel.stringValue = "Quotas updated: \(quotaDateText(limitState.observedAt))" + (limitState.isStale ? " (cached)" : "")
        } else {
            agTotalConvLabel.stringValue = "Limits unavailable (requires signed-in agy CLI)"
        }
        updateCardSize()

        // Activity bar: ratio of active to total, capped at 1
        let ratio = snapshot.totalConversationCount > 0
            ? Double(snapshot.activeConversationCount) / Double(max(snapshot.totalConversationCount, 1))
            : 0.0
        agActivityBar.updateRaw(
            title: "Recent activity ratio",
            usedPercent: ratio * 100.0,
            color: isActive ? .systemGreen : .systemGray
        )

        needsLayout = true
        needsDisplay = true
    }

    @objc private func refreshClaudeClicked(_ sender: NSButton) {
        onClaudeRefresh?()
    }

    func updateClaudeAPICost(_ state: ClaudeAPICostState) {
        claudeAPICostLabel.stringValue = claudeAPICostText(state)
        claudeAPICostLabel.toolTip = state.dataRefreshedAt.map { "Data complete through \(quotaDateText($0)) (lags up to 24h)" }
        updateCardSize()
        needsLayout = true
    }

    func updateClaude(_ state: ClaudeLimitState, tokenUsage: ClaudeTokenUsageSnapshot = .empty, isRefreshing: Bool = false) {
        claudeRefreshButton.isEnabled = !isRefreshing
        claudeRefreshButton.title = isRefreshing ? "Updating…" : "Refresh"
        claudeUpdatedLabel.stringValue = state.observedAt.map {
            "\(state.sourceName) · Updated: \(quotaDateText($0))" + (state.isStale ? " (cached)" : "")
        } ?? "Claude subscription usage"
        claudeMessageLabel.stringValue = isRefreshing && state.limits.isEmpty ? "Reading Claude usage…" : state.message
        claudeMessageLabel.toolTip = claudeMessageLabel.stringValue
        claudeSpendLabel.stringValue = state.extraUsageText ?? ""
        let summary = tokenUsage.summary
        let latest = summary.latestDelta.map { formatTokenCount($0) } ?? "-"
        claudeTokensLabel.stringValue = tokenUsage.hasLogs ? "5h: \(formatTokenCount(summary.fiveHourTotal)) · Latest: \(latest)" : "Local tokens: unavailable"
        claudeGraphCaptionLabel.stringValue = tokenUsage.hasLogs ? "Local tokens · 5-hour graph" : "No local Claude Code logs"
        claudeGraphView.update(buckets: summary.buckets, windowEnd: summary.observedAt)
        let reference = max(summary.todayTotal, summary.weekTotal, 1)
        claudeTodayUsageView.update(title: "Today",
            value: tokenUsage.hasLogs ? "\(formatTokenCount(summary.todayTotal)) tokens" : "-",
            subtitle: "this Mac · calendar day",
            fillRatio: Double(summary.todayTotal) / Double(reference), fillColor: .systemOrange)
        claudeWeekUsageView.update(title: "This week",
            value: tokenUsage.hasLogs ? "\(formatTokenCount(summary.weekTotal)) tokens" : "-",
            subtitle: "this Mac · Mon–Sun",
            fillRatio: Double(summary.weekTotal) / Double(reference), fillColor: .systemGreen)
        while claudeLimitViews.count < state.limits.count {
            let view = LimitUsageBarView()
            claudeLimitViews.append(view)
            claudePanel.addSubview(view)
        }
        while claudeLimitViews.count > state.limits.count {
            claudeLimitViews.removeLast().removeFromSuperview()
        }
        for (view, limit) in zip(claudeLimitViews, state.limits) {
            view.update(title: limit.name, bucket: limit.bucket, tokenText: nil,
                        resetText: limit.bucket.resetAt.map {
                            quotaResetText(Date(timeIntervalSince1970: $0), windowMinutes: limit.bucket.windowMinutes)
                        })
        }
        updateCardSize()
        needsLayout = true
        needsDisplay = true
    }

    private func updateCardSize() {
        let height = max(296 + CGFloat(additionalLimitViews.count * 28),
                         agLimitViews.isEmpty ? 268 : 150 + CGFloat(agLimitViews.count * 44),
                         (claudeMessageLabel.stringValue.isEmpty ? 288 : 324) + CGFloat(claudeLimitViews.count * 44)
                            + (claudeAPICostLabel.stringValue.isEmpty ? 0 : 20))
        if frame.height != height { setFrameSize(NSSize(width: frame.width, height: height)) }
    }

    // MARK: - Cursor update

    func updateCursor(
        snapshot: CursorActivitySnapshot,
        limitState: CursorLimitState,
        activeWindowSeconds: TimeInterval,
        now: Date = Date()
    ) {
        let isActive = snapshot.isActive(activeWindowSeconds: activeWindowSeconds, now: now)
        let statusText: String
        let statusColor: NSColor
        if isActive {
            statusText = "● Running"
            statusColor = .systemCyan
        } else {
            statusText = "○ Idle"
            statusColor = .secondaryLabelColor
        }
        cursorTitleLabel.stringValue = "Cursor Usage"
        cursorStatusLabel.stringValue = "Status: \(statusText)"
        cursorStatusLabel.textColor = statusColor

        let latestActivity = [snapshot.lastUserActivityDate, snapshot.lastAgentActivityDate].compactMap { $0 }.max()
        if let lastDate = latestActivity {
            let seconds = max(0, Int(now.timeIntervalSince(lastDate)))
            cursorLastActivityLabel.stringValue = "Last activity: \(formatActivityAge(seconds))"
        } else {
            cursorLastActivityLabel.stringValue = "Last activity: -"
        }

        if limitState.source == "live" {
            let reset = limitState.billingCycleEnd?.timeIntervalSince1970
            let apiBucket = limitState.apiPercentUsed.map { LimitBucket(usedPercent: $0, resetAt: reset) }
            let totalBucket = limitState.totalPercentUsed.map { LimitBucket(usedPercent: $0, resetAt: reset) }
            cursorAPILimitView.update(title: "API models", bucket: apiBucket, tokenText: nil)
            cursorTotalLimitView.update(title: "Monthly included", bucket: totalBucket, tokenText: nil)
            cursorSpendLabel.stringValue = cursorIncludedUsageText(limitState)
            cursorTokensLabel.stringValue = "On-demand: \(quotaMoneyText(limitState.onDemandSpendUSD))" +
                (limitState.billingCycleEnd.map { " · Resets \(quotaResetText($0))" } ?? "")
            cursorTokensLabel.toolTip = "Included and bonus usage are separate from on-demand charges."
            if limitState.isStale {
                cursorLastActivityLabel.stringValue = "Quotas updated: \(quotaDateText(limitState.observedAt)) (cached)"
            }
        } else {
            cursorAPILimitView.update(title: "API models", bucket: nil, tokenText: nil)
            cursorTotalLimitView.update(title: "Monthly included", bucket: nil, tokenText: nil)
            cursorSpendLabel.stringValue = "Included usage: unavailable"
            cursorTokensLabel.stringValue = "Limits require Cursor sign-in"
        }

        needsLayout = true
        needsDisplay = true
    }

    private func formatActivityAge(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s ago" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        let remainingMins = minutes % 60
        return "\(hours)h \(remainingMins)m ago"
    }

    // MARK: - Layout

    private static func formattedCodexTitle(isCompleted: Bool, modelName: String?) -> String {
        let base = isCompleted ? "Token Usage ✓" : "Token Usage"
        guard let modelName, !modelName.isEmpty else {
            return base
        }
        return "\(base) · \(modelName)"
    }

    override func layout() {
        super.layout()
        let outerInset: CGFloat = 14
        surfaceView.frame = NSRect(x: outerInset, y: 0, width: bounds.width - outerInset * 2, height: bounds.height)

        let inset: CGFloat = 20
        let tabHeight: CGFloat = 22
        let tabY = surfaceView.bounds.height - inset - tabHeight
        tabControl.frame = NSRect(x: inset, y: tabY, width: surfaceView.bounds.width - inset * 2, height: tabHeight)

        let panelTop: CGFloat
        if tabControl.isHidden {
            panelTop = surfaceView.bounds.height - 8
        } else {
            panelTop = tabY - 8
        }
        let panelHeight = panelTop
        let panelFrame = NSRect(x: 0, y: 0, width: surfaceView.bounds.width, height: panelHeight)
        codexPanel.frame = panelFrame
        cursorPanel.frame = panelFrame
        agPanel.frame = panelFrame
        claudePanel.frame = panelFrame

        layoutCodexPanel(inset: inset, panelHeight: panelHeight)
        layoutCursorPanel(inset: inset, panelHeight: panelHeight)
        layoutAGPanel(inset: inset, panelHeight: panelHeight)
        layoutClaudePanel(inset: inset, panelHeight: panelHeight)
    }

    private func layoutCodexPanel(inset: CGFloat, panelHeight: CGFloat) {
        let contentWidth = codexPanel.bounds.width - inset * 2
        let leftWidth = min(300, max(250, contentWidth * 0.63))
        let rightWidth = contentWidth - leftWidth - 18
        let leftX = inset
        let rightX = leftX + leftWidth + 18
        var leftTop = panelHeight - 4
        var rightTop = panelHeight - 4

        titleLabel.frame = NSRect(x: leftX, y: leftTop - 20, width: contentWidth, height: 20)
        leftTop -= 18
        contextWindowLabel.frame = NSRect(x: leftX, y: leftTop - 14, width: leftWidth, height: 14)
        leftTop -= 22
        rightTop -= 34

        elapsedLabel.frame = NSRect(x: leftX, y: leftTop - 16, width: leftWidth, height: 16)
        leftTop -= 20
        tokensLabel.frame = NSRect(x: leftX, y: leftTop - 16, width: leftWidth, height: 16)
        leftTop -= 24
        graphCaptionLabel.frame = NSRect(x: leftX, y: leftTop - 14, width: leftWidth, height: 14)
        leftTop -= 20
        graphView.frame = NSRect(x: leftX, y: leftTop - 24, width: leftWidth, height: 24)
        leftTop -= 36
        fiveHourLimitView.frame = NSRect(x: leftX, y: leftTop - 36, width: leftWidth, height: 36)
        leftTop -= 42
        weeklyLimitView.frame = NSRect(x: leftX, y: leftTop - 36, width: leftWidth, height: 36)
        leftTop -= 42
        for view in additionalLimitViews {
            leftTop -= 28
            view.frame = NSRect(x: leftX, y: leftTop - 22, width: leftWidth, height: 22)
        }

        todayUsageView.frame = NSRect(x: rightX, y: rightTop - 70, width: rightWidth, height: 64)
        rightTop -= 84
        weekUsageView.frame = NSRect(x: rightX, y: rightTop - 70, width: rightWidth, height: 64)
    }

    private func layoutCursorPanel(inset: CGFloat, panelHeight: CGFloat) {
        let contentWidth = cursorPanel.bounds.width - inset * 2
        var top = panelHeight - 4

        cursorTitleLabel.frame = NSRect(x: inset, y: top - 20, width: contentWidth, height: 20)
        top -= 28
        cursorStatusLabel.frame = NSRect(x: inset, y: top - 16, width: contentWidth, height: 16)
        top -= 22
        cursorLastActivityLabel.frame = NSRect(x: inset, y: top - 16, width: contentWidth, height: 16)
        top -= 22
        cursorSpendLabel.frame = NSRect(x: inset, y: top - 16, width: contentWidth, height: 16)
        top -= 22
        cursorTokensLabel.frame = NSRect(x: inset, y: top - 16, width: contentWidth, height: 16)
        top -= 22
        cursorAPILimitView.frame = NSRect(x: inset, y: top - 22, width: contentWidth, height: 22)
        top -= 28
        cursorTotalLimitView.frame = NSRect(x: inset, y: top - 22, width: contentWidth, height: 22)
    }

    private func layoutClaudePanel(inset: CGFloat, panelHeight: CGFloat) {
        let width = claudePanel.bounds.width - inset * 2
        var top = panelHeight - 4
        claudeTitleLabel.frame = NSRect(x: inset, y: top - 20, width: width - 90, height: 20)
        claudeRefreshButton.frame = NSRect(x: inset + width - 80, y: top - 22, width: 80, height: 24)
        top -= 28
        claudeUpdatedLabel.frame = NSRect(x: inset, y: top - 16, width: width, height: 16)
        top -= 22
        claudeMessageLabel.isHidden = claudeMessageLabel.stringValue.isEmpty
        if !claudeMessageLabel.isHidden {
            claudeMessageLabel.frame = NSRect(x: inset, y: top - 30, width: width, height: 30)
            top -= 36
        }
        let leftWidth = min(300, max(250, width * 0.63))
        let rightX = inset + leftWidth + 18
        let rightWidth = width - leftWidth - 18
        claudeTokensLabel.frame = NSRect(x: inset, y: top - 16, width: leftWidth, height: 16)
        claudeGraphCaptionLabel.frame = NSRect(x: inset, y: top - 40, width: leftWidth, height: 14)
        claudeGraphView.frame = NSRect(x: inset, y: top - 98, width: leftWidth, height: 46)
        claudeTodayUsageView.frame = NSRect(x: rightX, y: top - 64, width: rightWidth, height: 64)
        claudeWeekUsageView.frame = NSRect(x: rightX, y: top - 136, width: rightWidth, height: 64)
        top -= 148
        for view in claudeLimitViews {
            view.frame = NSRect(x: inset, y: top - 36, width: width, height: 36)
            top -= 44
        }
        claudeSpendLabel.frame = NSRect(x: inset, y: top - 16, width: width, height: 16)
        if !claudeSpendLabel.stringValue.isEmpty { top -= 20 }
        claudeAPICostLabel.frame = NSRect(x: inset, y: top - 16, width: width, height: 16)
    }

    private func layoutAGPanel(inset: CGFloat, panelHeight: CGFloat) {
        let contentWidth = agPanel.bounds.width - inset * 2
        var top = panelHeight - 4

        agTitleLabel.frame = NSRect(x: inset, y: top - 20, width: contentWidth, height: 20)
        top -= 28
        agStatusLabel.frame = NSRect(x: inset, y: top - 16, width: contentWidth, height: 16)
        top -= 22
        agLastActivityLabel.frame = NSRect(x: inset, y: top - 16, width: contentWidth, height: 16)
        top -= 22
        if !agLimitViews.isEmpty {
            for (view, label) in zip(agLimitViews, agResetLabels) {
                view.frame = NSRect(x: inset, y: top - 22, width: contentWidth, height: 22)
                top -= 26
                label.frame = NSRect(x: inset, y: top - 14, width: contentWidth, height: 14)
                top -= 18
            }
            return
        }
        agActiveConvLabel.frame = NSRect(x: inset, y: top - 16, width: contentWidth, height: 16)
        top -= 22
        agTotalConvLabel.frame = NSRect(x: inset, y: top - 14, width: contentWidth, height: 14)
        top -= 22
        agActivityBar.frame = NSRect(x: inset, y: top - 22, width: contentWidth, height: 22)
    }

    private static func makeLabel(font: NSFont, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = font
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.isEditable = false
        label.isBordered = false
        label.drawsBackground = false
        return label
    }
}

private final class UsageMetricBlockView: NSView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private var fillRatio: Double = 0
    private var fillColor = NSColor.systemBlue

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingTail

        valueLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        valueLabel.textColor = .labelColor
        valueLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.font = .systemFont(ofSize: 10, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail

        [titleLabel, valueLabel, subtitleLabel].forEach { label in
            label.isEditable = false
            label.isBordered = false
            label.drawsBackground = false
            addSubview(label)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(title: String, value: String, subtitle: String, fillRatio: Double, fillColor: NSColor) {
        titleLabel.stringValue = title
        valueLabel.stringValue = value
        subtitleLabel.stringValue = subtitle
        self.fillRatio = min(max(fillRatio, 0), 1)
        self.fillColor = fillColor
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        titleLabel.frame = NSRect(x: 0, y: bounds.height - 14, width: bounds.width, height: 14)
        valueLabel.frame = NSRect(x: 0, y: bounds.height - 30, width: bounds.width, height: 16)
        subtitleLabel.frame = NSRect(x: 0, y: 18, width: bounds.width, height: 12)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }

        let trackRect = CGRect(x: 0, y: 2, width: bounds.width, height: 6)
        context.setFillColor(NSColor.separatorColor.withAlphaComponent(0.28).cgColor)
        context.addPath(CGPath(roundedRect: trackRect, cornerWidth: 3, cornerHeight: 3, transform: nil))
        context.fillPath()

        let fillWidth = max(0, min(trackRect.width, trackRect.width * CGFloat(fillRatio)))
        let fillRect = CGRect(x: trackRect.minX, y: trackRect.minY, width: fillWidth, height: trackRect.height)
        context.setFillColor(fillColor.cgColor)
        context.addPath(CGPath(roundedRect: fillRect, cornerWidth: 3, cornerHeight: 3, transform: nil))
        context.fillPath()
    }
}

private final class LimitUsageBarView: NSView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private var usedPercent: Double?
    private var fillColor = NSColor.systemGreen

    override var isOpaque: Bool {
        false
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.isEditable = false
        titleLabel.isBordered = false
        titleLabel.drawsBackground = false
        addSubview(titleLabel)
        detailLabel.font = .systemFont(ofSize: 10, weight: .regular)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byClipping
        detailLabel.maximumNumberOfLines = 1
        detailLabel.isEditable = false
        detailLabel.isBordered = false
        detailLabel.drawsBackground = false
        addSubview(detailLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(title: String, bucket: LimitBucket?, tokenText: String?, resetText: String? = nil) {
        guard let bucket else {
            titleLabel.stringValue = "\(title): -"
            detailLabel.stringValue = ""
            usedPercent = nil
            needsDisplay = true
            return
        }

        let used = min(max(bucket.usedPercent, 0), 100)
        usedPercent = used
        fillColor = colorForRemaining(bucket.remainingPercent)
        if let resetText {
            titleLabel.stringValue = "\(title): \(Int(round(bucket.remainingPercent)))% left, \(Int(round(used)))% used"
            detailLabel.stringValue = [tokenText, "resets \(resetText)"].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        } else if let tokenText, !tokenText.isEmpty {
            detailLabel.stringValue = ""
            titleLabel.stringValue = "\(title): \(Int(round(bucket.remainingPercent)))% left, \(Int(round(used)))% used • \(tokenText)"
        } else {
            detailLabel.stringValue = ""
            titleLabel.stringValue = "\(title): \(Int(round(bucket.remainingPercent)))% left, \(Int(round(used)))% used"
        }
        needsLayout = true
        needsDisplay = true
    }

    /// LimitBucket 없이 직접 percent 값과 색상으로 바를 업데이트합니다 (AGY 활동 바용).
    func updateRaw(title: String, usedPercent: Double, color: NSColor) {
        titleLabel.stringValue = title
        detailLabel.stringValue = ""
        self.usedPercent = min(max(usedPercent, 0), 100)
        fillColor = color
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        if !detailLabel.stringValue.isEmpty {
            titleLabel.frame = NSRect(x: 0, y: bounds.height - 13, width: bounds.width, height: 13)
            detailLabel.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 12)
        } else {
            titleLabel.frame = NSRect(x: 0, y: bounds.height - 13, width: bounds.width, height: 13)
            detailLabel.frame = .zero
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }

        let trackRect = CGRect(x: 0, y: detailLabel.stringValue.isEmpty ? 1 : 14, width: bounds.width, height: 6)
        context.setFillColor(NSColor.separatorColor.withAlphaComponent(0.35).cgColor)
        context.addPath(CGPath(roundedRect: trackRect, cornerWidth: 3, cornerHeight: 3, transform: nil))
        context.fillPath()

        guard let usedPercent else {
            return
        }

        let fillWidth = max(0, min(trackRect.width, trackRect.width * CGFloat(usedPercent / 100.0)))
        let fillRect = CGRect(x: trackRect.minX, y: trackRect.minY, width: fillWidth, height: trackRect.height)
        context.setFillColor(fillColor.cgColor)
        context.addPath(CGPath(roundedRect: fillRect, cornerWidth: 3, cornerHeight: 3, transform: nil))
        context.fillPath()
    }

    private func colorForRemaining(_ remaining: Double) -> NSColor {
        switch remaining {
        case 50...:
            return .systemGreen
        case 20..<50:
            return .systemOrange
        default:
            return .systemRed
        }
    }
}

private final class TokenUsageGraphView: NSView {
    private var buckets: [Int] = Array(repeating: 0, count: 30)
    private var windowEnd: Date = Date()
    private var trackingAreaRef: NSTrackingArea?
    private let tooltipPopover = NSPopover()
    private let tooltipViewController = GraphTooltipViewController()
    private var lastHoveredIndex: Int?

    override var isOpaque: Bool {
        false
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.18).cgColor
        tooltipPopover.behavior = .transient
        tooltipPopover.contentSize = NSSize(width: 180, height: 56)
        tooltipPopover.contentViewController = tooltipViewController
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
    }

    func update(buckets: [Int], windowEnd: Date) {
        self.buckets = buckets
        self.windowEnd = windowEnd
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
        }
        let options: NSTrackingArea.Options = [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        let area = NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        lastHoveredIndex = nil
        tooltipPopover.performClose(nil)
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        guard let index = bucketIndex(at: point) else {
            if lastHoveredIndex != nil {
                lastHoveredIndex = nil
                tooltipPopover.performClose(nil)
                needsDisplay = true
            }
            return
        }

        guard index != lastHoveredIndex else {
            return
        }
        lastHoveredIndex = index
        let tooltip = tooltipText(for: index)
        tooltipViewController.update(title: tooltip.title, body: tooltip.body)
        let anchor = barRect(for: index).insetBy(dx: -1, dy: -1)
        if tooltipPopover.isShown {
            tooltipPopover.performClose(nil)
        }
        tooltipPopover.show(relativeTo: anchor, of: self, preferredEdge: .maxY)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }

        let rect = bounds.insetBy(dx: 1, dy: 2)
        let maxValue = buckets.max() ?? 0

        context.setFillColor(NSColor.separatorColor.withAlphaComponent(0.35).cgColor)
        context.fill(CGRect(x: rect.minX, y: rect.minY - 1, width: rect.width, height: 1))

        for (index, _) in buckets.enumerated() {
            let barRect = barRect(for: index)
            let color: NSColor = maxValue > 0 ? (index == lastHoveredIndex ? .systemTeal : .systemBlue) : .secondaryLabelColor
            context.setFillColor(color.cgColor)
            let path = CGPath(roundedRect: barRect, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
            context.addPath(path)
            context.fillPath()
        }
    }

    private func bucketIndex(at point: NSPoint) -> Int? {
        let rect = plotRect()
        guard rect.contains(point), !buckets.isEmpty else {
            return nil
        }

        let count = buckets.count
        let gap: CGFloat = 1.0
        let barWidth = max(1.0, (rect.width - CGFloat(count - 1) * gap) / CGFloat(count))
        let localX = point.x - rect.minX
        let step = barWidth + gap
        let index = Int(localX / step)
        guard index >= 0, index < count else {
            return nil
        }

        let barStart = CGFloat(index) * step
        guard localX >= barStart, localX <= barStart + barWidth else {
            return nil
        }
        return index
    }

    private func barRect(for index: Int) -> CGRect {
        let rect = plotRect()
        let count = max(buckets.count, 1)
        let gap: CGFloat = 1.0
        let barWidth = max(1.0, (rect.width - CGFloat(count - 1) * gap) / CGFloat(count))
        let maxValue = buckets.max() ?? 0
        let value = index < buckets.count ? buckets[index] : 0
        let ratio = maxValue > 0 ? CGFloat(value) / CGFloat(maxValue) : 0
        let height = max(2, rect.height * ratio)
        let x = rect.minX + CGFloat(index) * (barWidth + gap)
        return CGRect(x: x, y: rect.minY, width: barWidth, height: height)
    }

    private func plotRect() -> CGRect {
        bounds.insetBy(dx: 1, dy: 2)
    }

    private func tooltipText(for index: Int) -> (title: String, body: String) {
        let totalCount = buckets.indices.contains(index) ? buckets[index] : 0
        let windowSeconds: TimeInterval = 5 * 60 * 60
        let bucketCount = max(buckets.count, 1)
        let bucketWidth = windowSeconds / Double(bucketCount)
        let windowStart = windowEnd.timeIntervalSince1970 - windowSeconds
        let start = Date(timeIntervalSince1970: windowStart + Double(index) * bucketWidth)
        let end = Date(timeIntervalSince1970: windowStart + Double(index + 1) * bucketWidth)

        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.timeZone = TimeZone.current
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        let startText = formatter.string(from: start)
        let endText = formatter.string(from: end)

        return (
            title: "\(startText) - \(endText)",
            body: "\(totalCount) tokens"
        )
    }
}

private final class GraphTooltipViewController: NSViewController {
    private let titleLabel = NSTextField(labelWithString: "")
    private let bodyLabel = NSTextField(labelWithString: "")

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 180, height: 56))
        view.wantsLayer = true
        view.layer?.cornerRadius = 10
        view.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.98).cgColor
        view.layer?.borderWidth = 1
        view.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.5).cgColor

        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail

        bodyLabel.font = .systemFont(ofSize: 11, weight: .regular)
        bodyLabel.textColor = .secondaryLabelColor
        bodyLabel.lineBreakMode = .byTruncatingTail

        [titleLabel, bodyLabel].forEach { label in
            label.isEditable = false
            label.isBordered = false
            label.drawsBackground = false
            view.addSubview(label)
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let inset: CGFloat = 12
        titleLabel.frame = NSRect(x: inset, y: 31, width: view.bounds.width - inset * 2, height: 14)
        bodyLabel.frame = NSRect(x: inset, y: 12, width: view.bounds.width - inset * 2, height: 14)
    }

    func update(title: String, body: String) {
        titleLabel.stringValue = title
        bodyLabel.stringValue = body
        view.needsLayout = true
    }
}

private final class StatusPopupViewController: NSViewController {
    private let titleLabel = NSTextField(labelWithString: "")
    private let bodyLabel = NSTextField(labelWithString: "")
    private let badgeLabel = NSTextField(labelWithString: "")

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 180))
        view.wantsLayer = true
        view.layer?.cornerRadius = 12
        view.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.98).cgColor
        view.layer?.borderWidth = 1
        view.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.5).cgColor

        badgeLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        badgeLabel.textColor = .systemOrange
        badgeLabel.stringValue = "WAITING"

        titleLabel.font = .systemFont(ofSize: 18, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail

        bodyLabel.font = .systemFont(ofSize: 13, weight: .regular)
        bodyLabel.textColor = .secondaryLabelColor
        bodyLabel.lineBreakMode = .byWordWrapping
        bodyLabel.maximumNumberOfLines = 3

        [badgeLabel, titleLabel, bodyLabel].forEach { label in
            label.isEditable = false
            label.isBordered = false
            label.drawsBackground = false
            view.addSubview(label)
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let inset: CGFloat = 16
        badgeLabel.frame = NSRect(x: inset, y: view.bounds.height - 28, width: view.bounds.width - inset * 2, height: 14)
        titleLabel.frame = NSRect(x: inset, y: view.bounds.height - 56, width: view.bounds.width - inset * 2, height: 22)
        bodyLabel.frame = NSRect(x: inset, y: 16, width: view.bounds.width - inset * 2, height: view.bounds.height - 72)
    }

    func update(presentation: StatusPopoverPresentation) {
        badgeLabel.stringValue = presentation.badge
        badgeLabel.textColor = presentation.badge == "INPUT REQUIRED" ? .systemOrange : .systemBlue
        titleLabel.stringValue = presentation.title
        bodyLabel.stringValue = presentation.body
        view.setFrameSize(presentation.contentSize)
        preferredContentSize = presentation.contentSize
        view.needsLayout = true
    }

    func update(status: String, detail: String) {
        if let presentation = statusPopoverPresentation(status: status, detail: detail) {
            update(presentation: presentation)
            return
        }
        badgeLabel.stringValue = status.uppercased()
        badgeLabel.textColor = .secondaryLabelColor
        titleLabel.stringValue = "Codex"
        bodyLabel.stringValue = detail
        view.needsLayout = true
    }
}

private struct GitHubRelease: Decodable {
    let tag_name: String
    let assets: [GitHubAsset]
}

private struct GitHubAsset: Decodable {
    let name: String
    let browser_download_url: String
}

@MainActor
final class CodexMenuBarApp: NSObject, NSApplicationDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()
    private let isoFormatter = ISO8601DateFormatter()
    private var settings = AppSettings.defaults()
    private var timer: Timer?
    private var currentPayload: StatusPayload?
    private var currentLimitState = LimitState.empty
    private var currentTokenUsageStats = TokenUsageSummary.empty
    private var currentModelName: String?
    private var currentContextWindow: Int?
    private let statusTransitionHooks = CodexStatusTransitionHooks()
    private let menuIconRenderer = CodexMenuBarIconRenderer()
    private var lastLimitRefresh = Date.distantPast
    private var isRefreshingLimits = false
    private var manualPayload: StatusPayload?
    private var effectiveSource = "auto"
    private var cachedPayloadDate: Date?
    private var cachedPayload: StatusPayload?
    private var latestCodexActivity: Date?
    private var autoStartedAt: Date?
    private var settingsWindow: NSWindow?
    private var autoWatchCheckbox: NSButton?
    private var agWatchCheckbox: NSButton?
    private var cursorWatchCheckbox: NSButton?
    private var autoUpdateCheckbox: NSButton?
    private var activeWindowField: NSTextField?
    private var pollIntervalField: NSTextField?
    private var weeklyLimitField: NSTextField?
    private var fiveHourLimitField: NSTextField?
    private var anthropicAdminKeyField: NSSecureTextField?
    private let usageSummaryView = UsageSummaryCardView()
    private let resetCreditsMenuItem = NSMenuItem(title: "Reset credits: -", action: nil, keyEquivalent: "")
    private let statusPopover = NSPopover()
    private let statusPopupViewController = StatusPopupViewController()
    private var lastPopupStatus: String?
    private var lockFileDescriptor: Int32 = -1
    private var frameIndex = 0
    private var animationTimer: Timer?
    private var attentionAcknowledgedAt: Date?
    private var isCheckingForUpdates = false
    private var isDownloadingUpdate = false
    private var availableUpdateVersion: String?
    private var availableUpdateURL: URL?
    private var updateCheckTimer: Timer?

    // Last drawn state cache
    private var lastDrawnStatus: String?
    private var lastDrawnDetail: String?
    private var lastDrawnAgActiveConversationCount: Int?
    private var lastDrawnIsRecentlyCompleted: Bool?
    private var lastDrawnFrameIndex: Int?
    private var lastDrawnFiveHourUsagePercent: Double?
    private var lastDrawnWeeklyUsagePercent: Double?
    private var lastDrawnAgActive: Bool?
    private var lastDrawnAgStatus: String?
    private var lastDrawnCursorActive: Bool?
    private var lastDrawnCursorStatus: String?
    private var lastDrawnHasUpdate: Bool?

    // Shared Reader Instances
    private lazy var limitStateReader = LimitStateReader(codexHome: codexHome)
    private lazy var cursorActivityReader = CursorActivityReader(cursorHome: cursorHome)
    private lazy var cursorLimitReader = CursorLimitReader(cursorHome: cursorHome)
    private let antigravityLimitReader = AntigravityLimitReader()
    private let claudeLimitReader = ClaudeLimitReader()
    private let claudeTokenUsageReader = ClaudeTokenUsageReader()
    private var currentClaudeTokenUsage = ClaudeTokenUsageSnapshot.empty
    private var lastClaudeTokenRefresh = Date.distantPast
    private var isRefreshingClaudeTokens = false
    private var currentClaudeLimitState = ClaudeLimitState.empty
    private var lastClaudeLimitRefresh = Date.distantPast
    private let claudeAPICostReader = ClaudeAPICostReader()
    private var currentClaudeAPICostState = ClaudeAPICostState.empty
    private var lastClaudeAPICostRefresh = Date.distantPast
    private var isRefreshingClaudeAPICost = false
    private var isRefreshingClaudeLimits = false
    private lazy var antigravityActivityReader = AntigravityActivityReader(antigravityHome: antigravityHome)

    // Throttling tracking
    private var lastAntigravityCheck = Date.distantPast
    private var lastCursorCheck = Date.distantPast
    private var lastRuntimeSignalCheck = Date.distantPast
    private var lastRuntimeSignalModDate: Date?
    
    // Async state locks
    private var isRefreshingAntigravity = false
    private var isRefreshingCursorSnapshot = false
    private var isRefreshingRuntimeSignal = false
    
    // Cached background state
    private var currentRuntimeSignalSnapshot: CodexRuntimeSignalSnapshot?

    // MARK: - Antigravity
    private var currentAntigravityLimitState = AntigravityLimitState.empty
    private var lastAntigravityLimitRefresh = Date.distantPast
    private var isRefreshingAntigravityLimits = false
    private var isSystemSleeping = false
    private var currentAntigravitySnapshot = AntigravityActivitySnapshot.empty
    private var latestAntigravityActivity: Date?

    // MARK: - Cursor
    private var currentCursorSnapshot = CursorActivitySnapshot.empty
    private var latestCursorActivity: Date?
    private var currentCursorLimitState = CursorLimitState.empty
    private var lastCursorLimitRefresh = Date.distantPast
    private var isRefreshingCursorLimits = false
    private let cursorLimitRefreshInterval: TimeInterval = 300 // 5 minutes

    private let frames = ["|", "/", "-", "\\"]
    private let limitRefreshInterval: TimeInterval = 20
    private let animationFrameInterval: TimeInterval = 0.2

    private var statusFile: URL {
        if let override = ProcessInfo.processInfo.environment["CODEX_MENU_BAR_STATUS_FILE"], !override.isEmpty {
            return URL(fileURLWithPath: NSString(string: override).expandingTildeInPath)
        }
        return appSupportDirectory
            .appendingPathComponent("status.json")
    }

    private var settingsFile: URL {
        appSupportDirectory
            .appendingPathComponent("settings.json")
    }

    private var lockFile: URL {
        appSupportDirectory
            .appendingPathComponent("CodexMenuBar.lock")
    }

    private var appSupportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex-menu-bar")
    }

    private var codexActivityFiles: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let codex = home.appendingPathComponent(".codex")
        return [
            codex.appendingPathComponent("state_5.sqlite"),
        ]
    }

    private var codexHome: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex")
    }

    private var antigravityHome: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini")
            .appendingPathComponent("antigravity")
    }

    private var cursorHome: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Cursor")
    }

    private var modelsCacheFile: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex")
            .appendingPathComponent("models_cache.json")
    }

    /// Accessory apps have no main menu, so Cmd+C/V/X/A never reach text fields
    /// (e.g. the Settings window). A hidden Edit menu restores those shortcuts.
    private func installEditMenu() {
        let mainMenu = NSMenu()
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard acquireSingleInstanceLock() else {
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.accessory)
        installEditMenu()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        settings = readSettings()
        statusPopover.behavior = .transient
        statusPopover.contentSize = NSSize(width: 260, height: 110)
        statusPopover.contentViewController = statusPopupViewController
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(activeApplicationDidChange(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        usageSummaryView.onClaudeRefresh = { [weak self] in
            self?.refreshClaudeLimitStateIfNeeded(force: true, allowKeychainPrompt: true)
            self?.refreshClaudeTokenUsageIfNeeded(force: true)
            self?.refreshClaudeAPICostIfNeeded(force: true)
        }
        configureMenu()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(systemWillSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(systemDidWake(_:)), name: NSWorkspace.didWakeNotification, object: nil
        )
        refresh()
        scheduleTimer()
        scheduleAnimationTimerIfNeeded()

        // Schedule background update check 5 seconds after launch
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
            Task { @MainActor in
                self?.checkForUpdates(isUserInitiated: false)
            }
        }
        // Schedule background update check every 12 hours
        updateCheckTimer = Timer.scheduledTimer(withTimeInterval: 12 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkForUpdates(isUserInitiated: false)
            }
        }
    }

    private func scheduleTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(
            timeInterval: settings.pollIntervalSeconds,
            target: self,
            selector: #selector(timerFired(_:)),
            userInfo: nil,
            repeats: true
        )
    }

    private func scheduleAnimationTimerIfNeeded() {
        guard !isSystemSleeping else {
            animationTimer?.invalidate()
            animationTimer = nil
            return
        }
        if shouldAnimateMenuBarIcon() {
            if animationTimer == nil {
                let timer = Timer.scheduledTimer(
                    timeInterval: animationFrameInterval,
                    target: self,
                    selector: #selector(animationTimerFired(_:)),
                    userInfo: nil,
                    repeats: true
                )
                RunLoop.main.add(timer, forMode: .common)
                animationTimer = timer
            }
        } else {
            animationTimer?.invalidate()
            animationTimer = nil
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        antigravityLimitReader.setSuspended(true)
        cursorLimitReader.setSuspended(true)
        claudeLimitReader.setSuspended(true)
        claudeTokenUsageReader.setSuspended(true)
        claudeAPICostReader.setSuspended(true)
        updateCheckTimer?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        releaseSingleInstanceLock()
    }

    @objc private func timerFired(_ timer: Timer) {
        refresh()
    }

    @objc private func systemWillSleep(_ notification: Notification) {
        isSystemSleeping = true
        timer?.invalidate()
        animationTimer?.invalidate()
        animationTimer = nil
        antigravityLimitReader.setSuspended(true)
        cursorLimitReader.setSuspended(true)
        claudeLimitReader.setSuspended(true)
        claudeTokenUsageReader.setSuspended(true)
        claudeAPICostReader.setSuspended(true)
    }

    @objc private func systemDidWake(_ notification: Notification) {
        isSystemSleeping = false
        antigravityLimitReader.setSuspended(false)
        cursorLimitReader.setSuspended(false)
        claudeLimitReader.setSuspended(false)
        claudeTokenUsageReader.setSuspended(false)
        claudeAPICostReader.setSuspended(false)
        lastClaudeAPICostRefresh = .distantPast
        lastAntigravityLimitRefresh = .distantPast
        lastCursorLimitRefresh = .distantPast
        lastClaudeLimitRefresh = .distantPast
        lastClaudeTokenRefresh = .distantPast
        scheduleTimer()
        refresh()
        scheduleAnimationTimerIfNeeded()
    }

    @objc private func animationTimerFired(_ timer: Timer) {
        guard shouldAnimateMenuBarIcon() else {
            scheduleAnimationTimerIfNeeded()
            return
        }
        frameIndex = (frameIndex + 1) % frames.count
        updateMenuBarIcon()
    }

    @objc private func activeApplicationDidChange(_ notification: Notification) {
        guard
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
            codexMenuBarIsCodexApplication(bundleIdentifier: app.bundleIdentifier, localizedName: app.localizedName)
        else {
            return
        }
        acknowledgeAttentionStatus()
    }

    private func acknowledgeAttentionStatus() {
        let currentKind = CodexStatusKind(status: currentPayload?.status ?? "idle")
        if codexMenuBarStatusCanBeAcknowledged(currentKind) || isRecentlyCompleted() {
            attentionAcknowledgedAt = Date()
            refresh()
        }
    }

    private func configureMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        
        menu.addItem(NSMenuItem(title: "🔄 Check for Updates...", action: #selector(checkForUpdatesManually), keyEquivalent: "")) // 0
        menu.addItem(NSMenuItem.separator())                                                         // 1
        
        let headerItem = NSMenuItem(title: "Codex Menu Bar", action: #selector(openGitHub), keyEquivalent: "")
        headerItem.isEnabled = true
        menu.addItem(headerItem)                                                                     // 2
        menu.addItem(NSMenuItem.separator())                                                         // 3
        
        let summaryItem = NSMenuItem()
        summaryItem.isEnabled = false
        summaryItem.view = usageSummaryView
        menu.addItem(summaryItem)                                                                    // 4
        
        menu.addItem(NSMenuItem(title: "Codex Status: -", action: nil, keyEquivalent: ""))         // 5
        menu.addItem(NSMenuItem(title: "Detail: -", action: nil, keyEquivalent: ""))               // 6
        menu.addItem(NSMenuItem(title: "Source: -", action: nil, keyEquivalent: ""))               // 7
        menu.addItem(NSMenuItem(title: "Last Activity: -", action: nil, keyEquivalent: ""))        // 8
        menu.addItem(NSMenuItem(title: "Updated: -", action: nil, keyEquivalent: ""))              // 9
        menu.addItem(NSMenuItem.separator())                                                         // 10
        menu.addItem(NSMenuItem(title: "5-hour limit: -", action: nil, keyEquivalent: ""))         // 11
        menu.addItem(NSMenuItem(title: "Weekly limit: -", action: nil, keyEquivalent: ""))         // 12
        menu.addItem(NSMenuItem(title: "Limit source: -", action: nil, keyEquivalent: ""))         // 13
        resetCreditsMenuItem.isHidden = true
        menu.addItem(resetCreditsMenuItem)                                                          // 14
        menu.addItem(NSMenuItem.separator())                                                         // 15
        menu.addItem(NSMenuItem(title: "AGY: -", action: nil, keyEquivalent: ""))                  // 16
        menu.addItem(NSMenuItem(title: "AGY Activity: -", action: nil, keyEquivalent: ""))         // 17
        menu.addItem(NSMenuItem(title: "AGY Conversations: -", action: nil, keyEquivalent: ""))    // 18
        menu.addItem(NSMenuItem.separator())                                                         // 19
        
        menu.addItem(NSMenuItem(title: "Cursor: -", action: nil, keyEquivalent: ""))               // 20
        menu.addItem(NSMenuItem(title: "Cursor Activity: -", action: nil, keyEquivalent: ""))      // 21
        menu.addItem(NSMenuItem(title: "Cursor Quota: -", action: #selector(refreshCursorQuotaClicked), keyEquivalent: ""))         // 22
        menu.addItem(NSMenuItem.separator())                                                         // 23
        
        menu.addItem(NSMenuItem(title: "GitHub Repository...", action: #selector(openGitHub), keyEquivalent: "")) // 24
        menu.addItem(NSMenuItem(title: "Settings...", action: #selector(openSettings), keyEquivalent: ","))         // 25
        menu.addItem(NSMenuItem(title: "Open Status File", action: #selector(openStatusFile), keyEquivalent: "o")) // 26
        menu.addItem(NSMenuItem(title: "Reveal Status Folder", action: #selector(revealStatusFolder), keyEquivalent: "r")) // 27
        menu.addItem(NSMenuItem.separator())                                                         // 28
        menu.addItem(NSMenuItem(title: "Restart", action: #selector(restart), keyEquivalent: "R")) // 29
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q"))       // 30
        statusItem.menu = menu
    }

    private func refresh() {
        guard !isSystemSleeping else { return }
        manualPayload = readPayload()
        currentPayload = resolvePayload(manualPayload)
        refreshLimitStateIfNeeded()
        refreshAntigravitySnapshot()
        refreshAntigravityLimitStateIfNeeded()
        refreshCursorSnapshot()
        refreshRuntimeSignalSnapshot()
        refreshCursorLimitStateIfNeeded()
        refreshClaudeLimitStateIfNeeded()
        refreshClaudeTokenUsageIfNeeded()
        refreshClaudeAPICostIfNeeded()
        frameIndex = (frameIndex + 1) % frames.count
        updateMenuBarIcon()
        updateMenu()
    }

    private func refreshAntigravitySnapshot() {
        guard settings.antigravityWatchEnabled else {
            if currentAntigravitySnapshot.lastActivityDate != nil {
                currentAntigravitySnapshot = .empty
                latestAntigravityActivity = nil
            }
            return
        }
        let now = Date()
        guard now.timeIntervalSince(lastAntigravityCheck) >= 3.0 else {
            return
        }
        guard !isRefreshingAntigravity else {
            return
        }

        isRefreshingAntigravity = true
        lastAntigravityCheck = now
        let reader = antigravityActivityReader
        let activeWindowSecs = settings.activeWindowSeconds

        DispatchQueue.global(qos: .background).async { [reader] in
            let snapshot = reader.readSnapshot(activeWindowSeconds: activeWindowSecs)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.currentAntigravitySnapshot = snapshot
                self.latestAntigravityActivity = snapshot.lastActivityDate
                self.isRefreshingAntigravity = false
                self.updateMenuBarIcon()
                self.updateMenu()
            }
        }
    }

    private func refreshCursorSnapshot() {
        guard settings.cursorWatchEnabled else {
            if currentCursorSnapshot.lastUserActivityDate != nil {
                currentCursorSnapshot = .empty
                latestCursorActivity = nil
            }
            return
        }
        let now = Date()
        guard now.timeIntervalSince(lastCursorCheck) >= 3.0 else {
            return
        }
        guard !isRefreshingCursorSnapshot else {
            return
        }

        isRefreshingCursorSnapshot = true
        lastCursorCheck = now
        let reader = cursorActivityReader
        let activeWindowSecs = settings.activeWindowSeconds

        DispatchQueue.global(qos: .background).async { [reader] in
            let snapshot = reader.readSnapshot(activeWindowSeconds: activeWindowSecs)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.currentCursorSnapshot = snapshot
                self.latestCursorActivity = [snapshot.lastUserActivityDate, snapshot.lastAgentActivityDate].compactMap { $0 }.max()
                self.isRefreshingCursorSnapshot = false
                self.updateMenuBarIcon()
                self.updateMenu()
            }
        }
    }

    private func refreshRuntimeSignalSnapshot() {
        guard settings.autoWatchEnabled else {
            return
        }
        let now = Date()
        guard now.timeIntervalSince(lastRuntimeSignalCheck) >= 3.0 else {
            return
        }
        let modDate = limitStateReader.getLogsModificationDate()
        guard modDate != lastRuntimeSignalModDate else {
            return
        }
        guard !isRefreshingRuntimeSignal else {
            return
        }

        isRefreshingRuntimeSignal = true
        lastRuntimeSignalCheck = now
        let reader = limitStateReader

        DispatchQueue.global(qos: .background).async { [reader] in
            let snapshot = reader.readRuntimeSignalSnapshot()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.currentRuntimeSignalSnapshot = snapshot
                self.lastRuntimeSignalModDate = modDate
                self.isRefreshingRuntimeSignal = false
                self.updateMenuBarIcon()
                self.updateMenu()
            }
        }
    }

    private func refreshAntigravityLimitStateIfNeeded() {
        guard !isSystemSleeping, settings.antigravityWatchEnabled,
              Date().timeIntervalSince(lastAntigravityLimitRefresh) >= 300,
              !isRefreshingAntigravityLimits else { return }
        isRefreshingAntigravityLimits = true
        lastAntigravityLimitRefresh = Date()
        let reader = antigravityLimitReader
        DispatchQueue.global(qos: .utility).async { [reader, weak self] in
            let state = reader.readLatest()
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let state {
                    self.currentAntigravityLimitState = state
                } else {
                    self.currentAntigravityLimitState.isStale = true
                }
                self.isRefreshingAntigravityLimits = false
                self.updateMenu()
            }
        }
    }

    private func refreshClaudeTokenUsageIfNeeded(force: Bool = false) {
        guard !isSystemSleeping, !isRefreshingClaudeTokens,
              force || Date().timeIntervalSince(lastClaudeTokenRefresh) >= 20 else { return }
        isRefreshingClaudeTokens = true
        lastClaudeTokenRefresh = Date()
        let reader = claudeTokenUsageReader
        DispatchQueue.global(qos: .utility).async { [reader, weak self] in
            let snapshot = reader.readLatest()
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let snapshot { self.currentClaudeTokenUsage = snapshot }
                self.isRefreshingClaudeTokens = false
                self.updateMenu()
            }
        }
    }

    private func refreshClaudeLimitStateIfNeeded(force: Bool = false, allowKeychainPrompt: Bool = false) {
        guard !isSystemSleeping, !isRefreshingClaudeLimits,
              force || Date().timeIntervalSince(lastClaudeLimitRefresh) >= 300 else { return }
        isRefreshingClaudeLimits = true
        lastClaudeLimitRefresh = Date()
        usageSummaryView.updateClaude(currentClaudeLimitState, tokenUsage: currentClaudeTokenUsage, isRefreshing: true)
        let reader = claudeLimitReader
        DispatchQueue.global(qos: .utility).async { [reader, weak self] in
            let result = reader.readLatest(allowKeychainPrompt: allowKeychainPrompt)
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch result {
                case .success(let state): self.currentClaudeLimitState = state
                case .failure(let message, let identity):
                    if let identity, identity == self.currentClaudeLimitState.credentialID,
                       !self.currentClaudeLimitState.limits.isEmpty {
                        self.currentClaudeLimitState.isStale = true
                        self.currentClaudeLimitState.message = message
                    } else {
                        self.currentClaudeLimitState = ClaudeLimitState(message: message)
                    }
                }
                self.isRefreshingClaudeLimits = false
                self.updateMenuBarIcon()
                self.updateMenu()
            }
        }
    }

    /// Analytics data lags up to 24 hours, so polling every 30 minutes is enough.
    private func refreshClaudeAPICostIfNeeded(force: Bool = false) {
        guard !isSystemSleeping, !isRefreshingClaudeAPICost,
              force || Date().timeIntervalSince(lastClaudeAPICostRefresh) >= 1800 else { return }
        isRefreshingClaudeAPICost = true
        lastClaudeAPICostRefresh = Date()
        let reader = claudeAPICostReader
        DispatchQueue.global(qos: .utility).async { [reader] in
            let state = reader.read()
            Task { @MainActor [weak self] in
                guard let self else { return }
                if state.monthUSD == nil, self.currentClaudeAPICostState.monthUSD != nil, state.isConfigured {
                    self.currentClaudeAPICostState.isStale = true
                } else {
                    self.currentClaudeAPICostState = state
                }
                self.isRefreshingClaudeAPICost = false
                self.usageSummaryView.updateClaudeAPICost(self.currentClaudeAPICostState)
            }
        }
    }

    @objc private func refreshCursorQuotaClicked() {
        refreshCursorLimitStateIfNeeded(force: true, allowKeychainPrompt: true)
    }

    private func refreshCursorLimitStateIfNeeded(force: Bool = false, allowKeychainPrompt: Bool = false) {
        let now = Date()
        guard !isSystemSleeping, settings.cursorWatchEnabled else { return }

        guard force || now.timeIntervalSince(lastCursorLimitRefresh) >= cursorLimitRefreshInterval else {
            return
        }
        guard !isRefreshingCursorLimits else {
            return
        }

        isRefreshingCursorLimits = true
        lastCursorLimitRefresh = now
        let reader = cursorLimitReader

        DispatchQueue.global(qos: .utility).async { [reader] in
            let state = reader.readLiveUsage(allowKeychainPrompt: allowKeychainPrompt)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let state {
                    self.currentCursorLimitState = state
                } else {
                    self.currentCursorLimitState.isStale = true
                }
                self.isRefreshingCursorLimits = false
                self.updateMenuBarIcon()
                self.updateMenu()
            }
        }
    }

    private func refreshLimitStateIfNeeded(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastLimitRefresh) >= limitRefreshInterval else {
            return
        }
        guard !isRefreshingLimits else {
            return
        }

        isRefreshingLimits = true
        lastLimitRefresh = now
        let reader = limitStateReader
        let modelNameAtRefresh = currentPayload?.model ?? currentModelName

        DispatchQueue.global(qos: .utility).async { [reader] in
            let state = reader.readLatest()
            let tokenUsageStats = reader.readTokenUsageStats()
            let modelName = reader.readCurrentModelName()
            let contextWindow = reader.readCurrentContextWindow(for: modelName ?? modelNameAtRefresh)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.currentLimitState = state
                self.currentTokenUsageStats = tokenUsageStats
                self.currentModelName = modelName ?? self.currentPayload?.model ?? self.currentModelName
                self.currentContextWindow = contextWindow ?? self.currentPayload?.contextWindow ?? self.currentContextWindow
                self.isRefreshingLimits = false
                self.updateMenuBarIcon()
                self.updateMenu()
            }
        }
    }

    private func readPayload() -> StatusPayload? {
        guard let values = try? statusFile.resourceValues(forKeys: [.contentModificationDateKey]),
              let modDate = values.contentModificationDate else {
            cachedPayloadDate = nil
            cachedPayload = nil
            return nil
        }
        
        if let cachedDate = cachedPayloadDate, let cached = cachedPayload, modDate == cachedDate {
            return cached
        }
        
        guard let data = try? Data(contentsOf: statusFile),
              let decoded = try? decoder.decode(StatusPayload.self, from: data) else {
            return nil
        }
        
        cachedPayloadDate = modDate
        cachedPayload = decoded
        return decoded
    }

    private func readSettings() -> AppSettings {
        guard let data = try? Data(contentsOf: settingsFile),
              let decoded = try? decoder.decode(AppSettings.self, from: data) else {
            return AppSettings.defaults()
        }
        return decoded.sanitized()
    }

    private func writeSettings() {
        ensureStatusDirectory()
        guard let data = try? encoder.encode(settings.sanitized()) else {
            return
        }
        try? data.write(to: settingsFile, options: .atomic)
    }

    private func acquireSingleInstanceLock() -> Bool {
        ensureStatusDirectory()
        let fd = Darwin.open(lockFile.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            return true
        }

        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let existingPID = existingInstancePID()
            terminateExistingInstance(pid: existingPID, signal: SIGTERM)
            if !waitForLock(fd) {
                terminateExistingInstance(pid: existingPID, signal: SIGKILL)
                if !waitForLock(fd) {
                    close(fd)
                    return false
                }
            }
        }

        lockFileDescriptor = fd
        let pidText = "\(getpid())\n"
        _ = ftruncate(fd, 0)
        _ = pidText.withCString { pointer in
            write(fd, pointer, strlen(pointer))
        }
        return true
    }

    private func waitForLock(_ fd: Int32) -> Bool {
        for _ in 0..<30 {
            usleep(100_000)
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                return true
            }
        }
        return false
    }

    private func existingInstancePID() -> Int32? {
        guard
            let pidText = try? String(contentsOf: lockFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            let pid = Int32(pidText),
            pid > 0,
            pid != getpid()
        else {
            return nil
        }
        return pid
    }

    private func terminateExistingInstance(pid: Int32?, signal: Int32) {
        guard let pid else {
            return
        }
        if kill(pid, 0) == 0 {
            kill(pid, signal)
        }
    }

    private func releaseSingleInstanceLock() {
        guard lockFileDescriptor >= 0 else {
            return
        }
        flock(lockFileDescriptor, LOCK_UN)
        close(lockFileDescriptor)
        lockFileDescriptor = -1
    }

    private func resolvePayload(_ manual: StatusPayload?) -> StatusPayload {
        let raw = resolvePayloadRaw(manual)
        
        let finalStatus: String
        let finalDetail: String
        
        if availableUpdateVersion != nil {
            finalStatus = "update"
            finalDetail = "Update Available (\(availableUpdateVersion!))"
        } else if raw.status?.lowercased() == "running" {
            finalStatus = "running"
            finalDetail = raw.detail ?? "Codex is working"
        } else {
            finalStatus = "idle"
            finalDetail = "Ready"
        }
        
        return StatusPayload(
            status: finalStatus,
            detail: finalDetail,
            thread: raw.thread,
            progress: raw.progress,
            updatedAt: raw.updatedAt,
            startedAt: raw.startedAt,
            model: raw.model,
            contextWindow: raw.contextWindow,
            tokenUsage: raw.tokenUsage,
            antigravity: raw.antigravity
        )
    }

    private func resolvePayloadRaw(_ manual: StatusPayload?) -> StatusPayload {
        let now = Date()
        let activity = latestCodexActivityDate()
        latestCodexActivity = activity

        let autoActive = settings.autoWatchEnabled
            && activity.map { now.timeIntervalSince($0) <= settings.activeWindowSeconds } == true
            && !statusTransitionHooks.shouldSuppressAutoActive(at: now)

        if autoActive {
            if autoStartedAt == nil {
                autoStartedAt = activity ?? now
            }
        } else {
            autoStartedAt = nil
        }

        let manualStatus = manual?.status?.lowercased()
        let manualKind = CodexStatusKind(status: manualStatus ?? "idle")
        if let manual {
            switch manualKind {
            case .running:
                effectiveSource = "manual"
                let resolvedStatus = canonicalStatusText(for: manualKind)
                let manualDetail = manual.detail ?? ""
                let resolved = StatusPayload(
                    status: resolvedStatus,
                    detail: manualDetail.isEmpty ? defaultDetail(for: resolvedStatus) : manualDetail,
                    thread: manual.thread,
                    progress: manual.progress,
                    updatedAt: manual.updatedAt ?? isoFormatter.string(from: now),
                    startedAt: manual.startedAt ?? autoStartedAt.map { isoFormatter.string(from: $0) },
                    model: manual.model,
                    contextWindow: manual.contextWindow,
                    tokenUsage: manual.tokenUsage
                )
                _ = statusTransitionHooks.recordResolvedStatus(resolved.status ?? "running", at: now)
                return resolved
            case .idle:
                break
            }
        }

        if settings.autoWatchEnabled {
            if let runtimeSnapshot = currentRuntimeSignalSnapshot,
               let runtimeKind = codexResolvedRuntimeStatus(from: runtimeSnapshot) {
                let runtimeStatus = canonicalStatusText(for: runtimeKind)
                let runtimeDetail = defaultDetail(for: runtimeStatus)
                let runtimeDate = [
                    runtimeSnapshot.runningAt,
                    runtimeSnapshot.approvalAt,
                    runtimeSnapshot.completedAt,
                    runtimeSnapshot.waitingAt,
                    runtimeSnapshot.messageAt,
                    runtimeSnapshot.errorAt
                ].compactMap { $0 }.max() ?? now

                if codexMenuBarStatusCanBeAcknowledged(runtimeKind),
                   codexMenuBarAttentionStatusIsAcknowledged(
                       statusAt: runtimeDate,
                       acknowledgedAt: attentionAcknowledgedAt
                   )
                {
                    effectiveSource = "auto"
                    let resolved = StatusPayload(
                        status: "idle",
                        detail: "Ready",
                        thread: manual?.thread,
                        progress: manual?.progress,
                        updatedAt: isoFormatter.string(from: runtimeDate),
                        startedAt: nil,
                        model: manual?.model,
                        contextWindow: manual?.contextWindow,
                        tokenUsage: manual?.tokenUsage
                    )
                    _ = statusTransitionHooks.recordResolvedStatus(resolved.status ?? "idle", at: now)
                    return resolved
                }

                effectiveSource = "auto"
                let resolved = StatusPayload(
                    status: runtimeStatus,
                    detail: runtimeDetail,
                    thread: manual?.thread,
                    progress: manual?.progress,
                    updatedAt: isoFormatter.string(from: runtimeDate),
                    startedAt: runtimeKind == .running ? autoStartedAt.map { isoFormatter.string(from: $0) } : manual?.startedAt,
                    model: manual?.model,
                    contextWindow: manual?.contextWindow,
                    tokenUsage: manual?.tokenUsage
                )
                _ = statusTransitionHooks.recordResolvedStatus(resolved.status ?? "idle", at: now)
                return resolved
            }
        }

        if autoActive {
            effectiveSource = "auto"
            let resolved = StatusPayload(
                status: "running",
                detail: "Codex activity detected",
                thread: manual?.thread,
                progress: manual?.progress,
                updatedAt: isoFormatter.string(from: activity ?? now),
                startedAt: autoStartedAt.map { isoFormatter.string(from: $0) },
                model: manual?.model,
                contextWindow: manual?.contextWindow,
                tokenUsage: manual?.tokenUsage
            )
            _ = statusTransitionHooks.recordResolvedStatus(resolved.status ?? "running", at: now)
            return resolved
        }

        effectiveSource = manualStatus == "idle" ? "manual" : "auto"
        let resolved = StatusPayload(
            status: "idle",
            detail: manual?.detail ?? "Ready",
            thread: manual?.thread,
            progress: manual?.progress,
            updatedAt: manual?.updatedAt,
            startedAt: nil,
            model: manual?.model,
            contextWindow: manual?.contextWindow,
            tokenUsage: manual?.tokenUsage
        )
        _ = statusTransitionHooks.recordResolvedStatus(resolved.status ?? "idle", at: now)
        return resolved
    }

    private func canonicalStatusText(for kind: CodexStatusKind) -> String {
        switch kind {
        case .running:
            return "running"
        case .idle:
            return "idle"
        }
    }

    private func defaultDetail(for status: String) -> String {
        switch status {
        case "running":
            return "Codex is working"
        default:
            return "Codex is idle"
        }
    }

    private func latestCodexActivityDate() -> Date? {
        codexActivityFiles
            .compactMap { fileModificationDate($0) }
            .max()
    }

    private func fileModificationDate(_ url: URL) -> Date? {
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]) else {
            return nil
        }
        return values.contentModificationDate
    }

    private func manualUpdatedDate(_ payload: StatusPayload?) -> Date? {
        if let updatedAt = payload?.updatedAt, let parsed = parseISODate(updatedAt) {
            return parsed
        }
        return fileModificationDate(statusFile)
    }

    private func updateMenuBarIcon() {
        let status = currentPayload?.status?.lowercased() ?? "idle"
        let now = Date()
        let agActive = settings.antigravityWatchEnabled
            && currentAntigravitySnapshot.isActive(activeWindowSeconds: settings.activeWindowSeconds, now: now)
        let agStatus = settings.antigravityWatchEnabled ? currentPayload?.antigravity?.status : nil
        let cursorActive = settings.cursorWatchEnabled
            && currentCursorSnapshot.isActive(activeWindowSeconds: settings.activeWindowSeconds, now: now)
        let isCompleted = isRecentlyCompleted()
        // Menu bar bars follow Claude quotas; fall back to Codex when Claude data is unavailable.
        let claudeLimits = currentClaudeLimitState.limits
        let claudeFiveHour = claudeLimits.first { $0.name == "5h limit" }?.bucket.usedPercent
        let claudeWeekly = claudeLimits.first { $0.name == "Weekly limit" }?.bucket.usedPercent
        let useClaude = claudeFiveHour != nil || claudeWeekly != nil
        let fiveHourPercent = useClaude ? claudeFiveHour : currentLimitState.primary?.usedPercent
        let weeklyPercent = useClaude ? claudeWeekly : currentLimitState.secondary?.usedPercent
        let cursorStatus = cursorActive ? "running" : nil
        let hasUpdate = availableUpdateVersion != nil
        let detail = currentPayload?.detail ?? ""
        let agCount = currentAntigravitySnapshot.activeConversationCount
        let isAnimating = shouldAnimateMenuBarIcon()

        // Check if visual state has changed
        if lastDrawnStatus == status,
           lastDrawnDetail == detail,
           lastDrawnAgActiveConversationCount == agCount,
           lastDrawnIsRecentlyCompleted == isCompleted,
           (!isAnimating || lastDrawnFrameIndex == frameIndex),
           lastDrawnFiveHourUsagePercent == fiveHourPercent,
           lastDrawnWeeklyUsagePercent == weeklyPercent,
           lastDrawnAgActive == agActive,
           lastDrawnAgStatus == agStatus,
           lastDrawnCursorActive == cursorActive,
           lastDrawnCursorStatus == cursorStatus,
           lastDrawnHasUpdate == hasUpdate {
            // No change in visual state, skip redraw!
            return
        }
        
        // Cache the new visual state
        lastDrawnStatus = status
        lastDrawnDetail = detail
        lastDrawnAgActiveConversationCount = agCount
        lastDrawnIsRecentlyCompleted = isCompleted
        lastDrawnFrameIndex = frameIndex
        lastDrawnFiveHourUsagePercent = fiveHourPercent
        lastDrawnWeeklyUsagePercent = weeklyPercent
        lastDrawnAgActive = agActive
        lastDrawnAgStatus = agStatus
        lastDrawnCursorActive = cursorActive
        lastDrawnCursorStatus = cursorStatus
        lastDrawnHasUpdate = hasUpdate

        let iconImage = menuIconRenderer.image(
            status: status,
            isRecentlyCompleted: isCompleted,
            frameIndex: frameIndex,
            fiveHourUsagePercent: fiveHourPercent,
            weeklyUsagePercent: weeklyPercent,
            agActive: agActive,
            agStatus: agStatus,
            cursorActive: cursorActive,
            cursorStatus: cursorStatus,
            hasUpdate: hasUpdate
        )
        if let button = statusItem.button {
            button.image = iconImage
            button.imagePosition = .imageOnly
            button.title = ""
            button.attributedTitle = NSAttributedString(string: "")
            button.toolTip = tooltipText(for: status, agActive: agActive)
        }
        updateStatusPopover(for: status)
        scheduleAnimationTimerIfNeeded()
    }

    private func shouldAnimateMenuBarIcon() -> Bool {
        let status = currentPayload?.status?.lowercased() ?? "idle"
        let iconKind = codexMenuBarIconKind(status: status, isRecentlyCompleted: isRecentlyCompleted())
        
        // Spaceship floats/streaks when running
        if iconKind == .running {
            return true
        }

        return false
    }

    private func updateMenu() {
        guard let menu = statusItem.menu else { return }
        let status = currentPayload?.status ?? "idle"
        let detail = currentPayload?.detail ?? "Ready"
        let updated = formattedUpdatedAt(currentPayload?.updatedAt)
        let activity = activityText()
        let completionText = isRecentlyCompleted() ? "Completed" : status.capitalized
        let now = Date()

        // Update header to reflect combined state
        let agActive = currentAntigravitySnapshot.isActive(activeWindowSeconds: settings.activeWindowSeconds, now: now)
        let cursorActive = currentCursorSnapshot.isActive(activeWindowSeconds: settings.activeWindowSeconds, now: now)
        
        let baseHeaderTitle: String
        if agActive && cursorActive && status != "idle" {
            baseHeaderTitle = "Codex+AGY+Cursor"
        } else if agActive && cursorActive {
            baseHeaderTitle = "AGY + Cursor"
        } else if cursorActive && status != "idle" {
            baseHeaderTitle = "Codex + Cursor"
        } else if cursorActive {
            baseHeaderTitle = "Cursor Running"
        } else if agActive && status != "idle" {
            baseHeaderTitle = "Codex + AGY"
        } else if agActive {
            baseHeaderTitle = "AGY Running"
        } else {
            baseHeaderTitle = "Codex Menu Bar"
        }
        let headerTitle = "\(baseHeaderTitle) v\(currentVersion) (\(buildDate)) by choihunchul"
        menu.item(at: 2)?.title = headerTitle

        if let summaryItem = menu.item(at: 4) {
            summaryItem.view = usageSummaryView
        }

        usageSummaryView.configureTabs(
            antigravityEnabled: settings.antigravityWatchEnabled,
            cursorEnabled: settings.cursorWatchEnabled
        )

        usageSummaryView.update(
            elapsed: elapsedText(),
            tokens: tokenText(),
            buckets: currentTokenUsageStats.buckets,
            todayTokens: currentTokenUsageStats.todayTotal,
            weekTokens: currentTokenUsageStats.weekTotal,
            fiveHourTokens: currentTokenUsageStats.fiveHourTotal,
            weeklyTokens: currentTokenUsageStats.weekTotal,
            fiveHourLimit: currentLimitState.primary,
            weeklyLimit: currentLimitState.secondary,
            additionalLimits: currentLimitState.additionalLimits,
            bucketWindowEnd: currentTokenUsageStats.observedAt,
            modelName: currentPayload?.model ?? currentModelName,
            contextWindow: currentPayload?.contextWindow ?? currentContextWindow,
            isCompleted: isRecentlyCompleted()
        )

        usageSummaryView.updateAntigravity(
            snapshot: currentAntigravitySnapshot,
            limitState: currentAntigravityLimitState,
            activeWindowSeconds: settings.activeWindowSeconds,
            now: now
        )

        usageSummaryView.updateClaude(currentClaudeLimitState, tokenUsage: currentClaudeTokenUsage, isRefreshing: isRefreshingClaudeLimits)

        usageSummaryView.updateCursor(
            snapshot: currentCursorSnapshot,
            limitState: currentCursorLimitState,
            activeWindowSeconds: settings.activeWindowSeconds,
            now: now
        )

        menu.item(at: 5)?.title = "Codex Status: \(completionText)"
        menu.item(at: 6)?.title = "Detail: \(detail)"
        menu.item(at: 7)?.title = "Source: \(effectiveSource)"
        menu.item(at: 8)?.title = "Last Activity: \(activity)"
        menu.item(at: 9)?.title = "Updated: \(updated)"
        menu.item(at: 11)?.title = "5-hour limit: \(limitDetailText(currentLimitState.primary, fallback: settings.fiveHourLimitText))"
        menu.item(at: 12)?.title = "Weekly limit: \(limitDetailText(currentLimitState.secondary, fallback: settings.weeklyLimitText))"
        menu.item(at: 13)?.title = "Limit source: \(currentLimitState.source)"

        let resetCreditsCount = currentLimitState.resetCreditsAvailableCount ?? 0
        resetCreditsMenuItem.title = "Reset credits: \(resetCreditsCount)"
        resetCreditsMenuItem.isHidden = resetCreditsCount <= 0

        // AGY section visibility and update
        let showAGY = settings.antigravityWatchEnabled
        menu.item(at: 15)?.isHidden = !showAGY
        menu.item(at: 16)?.isHidden = !showAGY
        menu.item(at: 17)?.isHidden = !showAGY
        menu.item(at: 18)?.isHidden = !showAGY

        if showAGY {
            let agStatusText: String
            let agPayload = currentPayload?.antigravity
            let agStatus = agPayload?.status?.lowercased() ?? "idle"
            
            let normalizedAgStatus: String
            if agStatus.contains("thinking")
                || agStatus.contains("running_command")
                || agStatus.contains("running command")
                || agStatus.contains("working")
                || agStatus == "running"
            {
                normalizedAgStatus = "running"
            } else {
                normalizedAgStatus = "idle"
            }
            
            if normalizedAgStatus == "running" || agActive {
                let count = currentAntigravitySnapshot.activeConversationCount
                agStatusText = "● Running (\(count) active)"
            } else if let lastDate = currentAntigravitySnapshot.lastActivityDate {
                let seconds = max(0, Int(now.timeIntervalSince(lastDate)))
                agStatusText = "Idle (\(seconds)s ago)"
            } else {
                agStatusText = "Idle"
            }
            menu.item(at: 16)?.title = "AGY: \(agStatusText)"
            
            if let detail = agPayload?.detail, !detail.isEmpty, normalizedAgStatus != "idle" {
                menu.item(at: 17)?.title = "AGY Detail: \(detail)"
            } else {
                let agActivityText: String
                if let lastDate = currentAntigravitySnapshot.lastActivityDate {
                    let seconds = max(0, Int(now.timeIntervalSince(lastDate)))
                    agActivityText = formatActivityAgeShort(seconds)
                } else {
                    agActivityText = "-"
                }
                menu.item(at: 17)?.title = "AGY Activity: \(agActivityText) ago"
            }
            menu.item(at: 18)?.title = "AGY Conversations: \(currentAntigravitySnapshot.totalConversationCount) total"
        }

        // Cursor section visibility and update
        let showCursor = settings.cursorWatchEnabled
        menu.item(at: 19)?.isHidden = !showCursor
        menu.item(at: 20)?.isHidden = !showCursor
        menu.item(at: 21)?.isHidden = !showCursor
        menu.item(at: 22)?.isHidden = !showCursor

        if showCursor {
            let cursorStatusText = cursorActive ? "● Running" : "○ Idle"
            menu.item(at: 20)?.title = "Cursor: \(cursorStatusText)"
            
            let cursorActivityText: String
            if let lastDate = latestCursorActivity {
                let seconds = max(0, Int(now.timeIntervalSince(lastDate)))
                cursorActivityText = "\(formatActivityAgeShort(seconds)) ago"
            } else {
                cursorActivityText = "-"
            }
            menu.item(at: 21)?.title = "Cursor Activity: \(cursorActivityText)"
            
            let quotaText: String
            if currentCursorLimitState.source == "live" {
                let totalUsed = currentCursorLimitState.totalPercentUsed.map { String(format: "%.1f%% used", $0) } ?? "-"
                let reset = currentCursorLimitState.billingCycleEnd.map { " | resets \(quotaResetText($0))" } ?? ""
                quotaText = "\(totalUsed) | \(cursorIncludedUsageText(currentCursorLimitState))\(reset)" + (currentCursorLimitState.isStale ? " (cached)" : "")
            } else {
                quotaText = "No data (click to allow Keychain)"
            }
            menu.item(at: 22)?.title = "Cursor Quota: \(quotaText)"
        }
    }

    private func formatActivityAgeShort(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        let remainingMins = minutes % 60
        return "\(hours)h\(remainingMins)m"
    }

    private func limitDetailText(_ bucket: LimitBucket?, fallback: String?) -> String {
        guard let bucket else {
            return fallback ?? "-"
        }
        var pieces = [
            "\(formatPercent(bucket.remainingPercent)) left",
            "\(formatPercent(bucket.usedPercent)) used"
        ]
        if let reset = bucket.resetAt {
            let includeDate = (bucket.windowMinutes ?? 0) >= 24 * 60
            pieces.append("resets \(formatReset(reset, includeDate: includeDate))")
        }
        return pieces.joined(separator: ", ")
    }

    private func formatPercent(_ value: Double) -> String {
        "\(Int(round(value)))%"
    }

    private func formatReset(_ timestamp: TimeInterval, includeDate: Bool) -> String {
        let date = Date(timeIntervalSince1970: timestamp)
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.timeZone = TimeZone.current
        if includeDate {
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            return formatter.string(from: date)
        }

        let calendar = Calendar.current
        formatter.dateFormat = "HH:mm"
        let time = formatter.string(from: date)
        if calendar.isDateInToday(date) {
            return "today \(time)"
        }
        if calendar.isDateInTomorrow(date) {
            return "tomorrow \(time)"
        }

        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private func formattedUpdatedAt(_ value: String?) -> String {
        guard let value, !value.isEmpty else {
            return "-"
        }
        guard let date = parseISODate(value) else {
            return value
        }

        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    private func parseISODate(_ value: String) -> Date? {
        if let date = isoFormatter.date(from: value) {
            return date
        }

        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractionalFormatter.date(from: value)
    }

    private func tooltipText(for status: String, agActive: Bool = false) -> String {
        var parts: [String] = []

        if isRecentlyCompleted() && status == "idle" {
            if let detail = currentPayload?.detail, !detail.isEmpty {
                parts.append("Codex complete: \(detail)")
            } else {
                parts.append("Codex complete")
            }
        } else if let detail = currentPayload?.detail, !detail.isEmpty {
            parts.append("Codex \(status): \(detail)")
        } else {
            parts.append("Codex \(status)")
        }

        if agActive {
            let count = currentAntigravitySnapshot.activeConversationCount
            parts.append("AGY: \(count) active conversation\(count == 1 ? "" : "s")")
        }

        return parts.joined(separator: " · ")
    }

    private func updateStatusPopover(for status: String) {
        if statusPopover.isShown {
            statusPopover.performClose(nil)
        }
        lastPopupStatus = nil
    }

    private func isRecentlyCompleted() -> Bool {
        return false
    }

    private func elapsedText() -> String {
        if let startedAt = currentPayload?.startedAt,
           let date = parseISODate(startedAt) {
            return formatDuration(since: date)
        }

        if let latestObservedAt = currentTokenUsageStats.latestObservedAt {
            return "latest turn \(formatDuration(since: latestObservedAt)) ago"
        }

        return "-"
    }

    private func formatDuration(since date: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        let hours = seconds / 3600
        let minutes = seconds / 60
        let remainingMinutes = (seconds % 3600) / 60
        let remainder = seconds % 60
        if hours > 0 {
            return "\(hours)h \(remainingMinutes)m"
        }
        if minutes > 0 {
            return "\(minutes)m \(remainder)s"
        }
        return "\(remainder)s"
    }

    private func tokenText() -> String {
        if let latestDelta = currentTokenUsageStats.latestDelta {
            return "\(formatTokenCount(latestDelta)) latest / \(formatTokenCount(currentTokenUsageStats.fiveHourTotal)) 5h"
        }
        if let latestTotal = currentTokenUsageStats.latestTotal {
            return "\(formatTokenCount(latestTotal)) latest total / \(formatTokenCount(currentTokenUsageStats.fiveHourTotal)) 5h"
        }
        guard let usage = currentPayload?.tokenUsage else {
            return currentTokenUsageStats.fiveHourTotal > 0 ? "\(formatTokenCount(currentTokenUsageStats.fiveHourTotal)) 5h" : "-"
        }
        if let total = usage.totalTokens {
            return "\(formatTokenCount(total)) total"
        }
        let input = usage.inputTokens ?? 0
        let output = usage.outputTokens ?? 0
        if input == 0 && output == 0 {
            return "-"
        }
        return "\(formatTokenCount(input)) in / \(formatTokenCount(output)) out"
    }

    private func tokenGraphText() -> String {
        let graph = sparkline(for: currentTokenUsageStats.buckets)
        let total = formatTokenCount(currentTokenUsageStats.fiveHourTotal)
        return "\(graph) \(total)"
    }

    private func sparkline(for buckets: [Int]) -> String {
        let levels = Array("▁▂▃▄▅▆▇█")
        guard let maxValue = buckets.max(), maxValue > 0 else {
            return String(repeating: "·", count: max(buckets.count, 30))
        }
        return buckets.map { value in
            if value <= 0 {
                return "▁"
            }
            let scaled = Double(value) / Double(maxValue)
            let index = min(levels.count - 1, max(0, Int(ceil(scaled * Double(levels.count))) - 1))
            return String(levels[index])
        }.joined()
    }

    private func formatTokenCount(_ value: Int) -> String {
        let absolute = abs(value)
        if absolute >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000.0)
        }
        if absolute >= 10_000 {
            return "\(Int(round(Double(value) / 1_000.0)))k"
        }
        if absolute >= 1_000 {
            return String(format: "%.1fk", Double(value) / 1_000.0)
        }
        return "\(value)"
    }

    private func activityText() -> String {
        guard let latestCodexActivity else {
            return settings.autoWatchEnabled ? "-" : "disabled"
        }
        let seconds = max(0, Int(Date().timeIntervalSince(latestCodexActivity)))
        return "\(seconds)s ago"
    }

    private var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.13"
    }

    private var buildDate: String {
        if let plistDate = Bundle.main.infoDictionary?["CFBuildDate"] as? String {
            return plistDate
        }
        if let executableURL = Bundle.main.executableURL,
           let attributes = try? FileManager.default.attributesOfItem(atPath: executableURL.path),
           let modificationDate = attributes[.modificationDate] as? Date {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter.string(from: modificationDate)
        }
        return "2026-06-05"
    }

    @objc private func openGitHub() {
        if let url = URL(string: "https://github.com/choihunchul/codex-menu-bar") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openSettings() {
        if let settingsWindow {
            settingsWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 380),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Codex Menu Bar Settings"
        window.isReleasedWhenClosed = false
        window.center()

        let view = NSView(frame: window.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 420, height: 410))

        let checkbox = NSButton(checkboxWithTitle: "Auto watch Codex activity", target: nil, action: nil)
        checkbox.frame = NSRect(x: 24, y: 356, width: 280, height: 24)
        checkbox.state = settings.autoWatchEnabled ? .on : .off
        view.addSubview(checkbox)
        autoWatchCheckbox = checkbox

        let agCheckbox = NSButton(checkboxWithTitle: "Auto watch Antigravity activity", target: nil, action: nil)
        agCheckbox.frame = NSRect(x: 24, y: 326, width: 280, height: 24)
        agCheckbox.state = settings.antigravityWatchEnabled ? .on : .off
        view.addSubview(agCheckbox)
        agWatchCheckbox = agCheckbox

        let cursorCheckbox = NSButton(checkboxWithTitle: "Auto watch Cursor activity", target: nil, action: nil)
        cursorCheckbox.frame = NSRect(x: 24, y: 296, width: 280, height: 24)
        cursorCheckbox.state = settings.cursorWatchEnabled ? .on : .off
        view.addSubview(cursorCheckbox)
        cursorWatchCheckbox = cursorCheckbox

        let updateCheckbox = NSButton(checkboxWithTitle: "Auto check for updates", target: nil, action: nil)
        updateCheckbox.frame = NSRect(x: 24, y: 266, width: 280, height: 24)
        updateCheckbox.state = (settings.autoUpdateEnabled ?? true) ? .on : .off
        view.addSubview(updateCheckbox)
        autoUpdateCheckbox = updateCheckbox

        let activeLabel = NSTextField(labelWithString: "Active window seconds")
        activeLabel.frame = NSRect(x: 24, y: 218, width: 170, height: 20)
        view.addSubview(activeLabel)

        let activeField = NSTextField(string: formatSeconds(settings.activeWindowSeconds))
        activeField.frame = NSRect(x: 260, y: 214, width: 110, height: 26)
        activeField.alignment = .right
        view.addSubview(activeField)
        activeWindowField = activeField

        let pollLabel = NSTextField(labelWithString: "Poll interval seconds")
        pollLabel.frame = NSRect(x: 24, y: 180, width: 170, height: 20)
        view.addSubview(pollLabel)

        let pollField = NSTextField(string: formatSeconds(settings.pollIntervalSeconds))
        pollField.frame = NSRect(x: 260, y: 176, width: 110, height: 26)
        pollField.alignment = .right
        view.addSubview(pollField)
        pollIntervalField = pollField

        let weeklyLabel = NSTextField(labelWithString: "Weekly limit")
        weeklyLabel.frame = NSRect(x: 24, y: 140, width: 170, height: 20)
        view.addSubview(weeklyLabel)

        let weeklyField = NSTextField(string: settings.weeklyLimitText ?? "")
        weeklyField.placeholderString = "ex: 42% used, resets Mon"
        weeklyField.frame = NSRect(x: 150, y: 136, width: 220, height: 26)
        view.addSubview(weeklyField)
        weeklyLimitField = weeklyField

        let fiveHourLabel = NSTextField(labelWithString: "5-hour limit")
        fiveHourLabel.frame = NSRect(x: 24, y: 102, width: 170, height: 20)
        view.addSubview(fiveHourLabel)

        let fiveHourField = NSTextField(string: settings.fiveHourLimitText ?? "")
        fiveHourField.placeholderString = "ex: 12 left, resets 17:30"
        fiveHourField.frame = NSRect(x: 150, y: 98, width: 220, height: 26)
        view.addSubview(fiveHourField)
        fiveHourLimitField = fiveHourField

        let adminKeyLabel = NSTextField(labelWithString: "Anthropic Admin key")
        adminKeyLabel.frame = NSRect(x: 24, y: 66, width: 130, height: 20)
        view.addSubview(adminKeyLabel)

        let adminKeyField = NSSecureTextField(string: ClaudeAPICostReader.readAdminKey(environment: [:]) ?? "")
        adminKeyField.placeholderString = "sk-ant-admin… (API spend)"
        adminKeyField.frame = NSRect(x: 150, y: 62, width: 220, height: 26)
        view.addSubview(adminKeyField)
        anthropicAdminKeyField = adminKeyField

        let saveButton = NSButton(title: "Save", target: self, action: #selector(saveSettingsFromWindow))
        saveButton.bezelStyle = .rounded
        saveButton.frame = NSRect(x: 306, y: 24, width: 80, height: 32)
        view.addSubview(saveButton)

        let resetButton = NSButton(title: "Defaults", target: self, action: #selector(resetSettingsWindow))
        resetButton.bezelStyle = .rounded
        resetButton.frame = NSRect(x: 210, y: 24, width: 86, height: 32)
        view.addSubview(resetButton)

        window.contentView = view
        window.delegate = self
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func saveSettingsFromWindow() {
        guard
            let activeRaw = activeWindowField?.stringValue,
            let pollRaw = pollIntervalField?.stringValue,
            let active = TimeInterval(activeRaw),
            let poll = TimeInterval(pollRaw)
        else {
            NSSound.beep()
            return
        }

        settings = AppSettings(
            autoWatchEnabled: autoWatchCheckbox?.state == .on,
            antigravityWatchEnabled: agWatchCheckbox?.state == .on,
            cursorWatchEnabled: cursorWatchCheckbox?.state == .on,
            activeWindowSeconds: active,
            pollIntervalSeconds: poll,
            weeklyLimitText: weeklyLimitField?.stringValue,
            fiveHourLimitText: fiveHourLimitField?.stringValue,
            autoUpdateEnabled: autoUpdateCheckbox?.state == .on
        ).sanitized()
        writeSettings()
        if let adminKey = anthropicAdminKeyField?.stringValue,
           adminKey != (ClaudeAPICostReader.readAdminKey(environment: [:]) ?? "") {
            do {
                try ClaudeAPICostReader.saveAdminKey(adminKey)
            } catch {
                NSSound.beep()
            }
            refreshClaudeAPICostIfNeeded(force: true)
        }
        scheduleTimer()
        refresh()
        settingsWindow?.close()
    }

    @objc private func resetSettingsWindow() {
        settings = AppSettings.defaults()
        autoWatchCheckbox?.state = settings.autoWatchEnabled ? .on : .off
        agWatchCheckbox?.state = settings.antigravityWatchEnabled ? .on : .off
        cursorWatchCheckbox?.state = settings.cursorWatchEnabled ? .on : .off
        autoUpdateCheckbox?.state = (settings.autoUpdateEnabled ?? true) ? .on : .off
        activeWindowField?.stringValue = formatSeconds(settings.activeWindowSeconds)
        pollIntervalField?.stringValue = formatSeconds(settings.pollIntervalSeconds)
        weeklyLimitField?.stringValue = settings.weeklyLimitText ?? ""
        fiveHourLimitField?.stringValue = settings.fiveHourLimitText ?? ""
    }

    private func formatSeconds(_ value: TimeInterval) -> String {
        String(format: "%.2f", value)
            .replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }

    @objc private func openStatusFile() {
        ensureStatusDirectory()
        if !FileManager.default.fileExists(atPath: statusFile.path) {
            let empty = """
            {
              "status": "idle",
              "detail": "Ready",
              "updatedAt": "\(isoFormatter.string(from: Date()))"
            }
            """
            try? empty.write(to: statusFile, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open(statusFile)
    }

    @objc private func revealStatusFolder() {
        ensureStatusDirectory()
        NSWorkspace.shared.open(statusFile.deletingLastPathComponent())
    }

    @objc private func restart() {
        guard relaunchApplication() else {
            showRestartFailureAlert()
            return
        }
        releaseSingleInstanceLock()
        NSApp.terminate(nil)
    }

    private func relaunchApplication() -> Bool {
        guard let executableURL = codexMenuBarExecutableURL(
            bundleExecutableURL: Bundle.main.executableURL,
            processArguments: ProcessInfo.processInfo.arguments
        ) else {
            return false
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", codexMenuBarRelaunchShellCommand(executableURL: executableURL)]
        process.environment = ProcessInfo.processInfo.environment

        do {
            try process.run()
            return true
        } catch {
            return false
        }
    }

    private func showRestartFailureAlert() {
        let alert = NSAlert()
        alert.messageText = "Restart Failed"
        alert.informativeText = "Codex Menu Bar could not start a new process."
        alert.alertStyle = .warning
        alert.runModal()
    }

    @objc private func checkForUpdatesManually() {
        checkForUpdates(isUserInitiated: true)
    }

    private func checkForUpdates(isUserInitiated: Bool) {
        if !isUserInitiated && !(settings.autoUpdateEnabled ?? true) {
            return
        }

        guard !isCheckingForUpdates && !isDownloadingUpdate else { return }
        isCheckingForUpdates = true

        if isUserInitiated {
            updateMenuItemTitle("Checking for Updates...")
        }

        let url = URL(string: "https://api.github.com/repos/choihunchul/codex-menu-bar/releases/latest")!
        var request = URLRequest(url: url)
        request.setValue("CodexMenuBar", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 10.0

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            DispatchQueue.main.async {
                self.isCheckingForUpdates = false
                
                guard let data, error == nil,
                      let release = try? JSONDecoder().decode(GitHubRelease.self, from: data) else {
                    self.updateMenuItemTitle("Check for Updates...")
                    if isUserInitiated {
                        self.showAlert(title: "Connection Failed", message: "Could not connect to GitHub to check for updates.")
                    }
                    return
                }

                let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
                let tagVersion = release.tag_name.hasPrefix("v") ? String(release.tag_name.dropFirst()) : release.tag_name

                if tagVersion.compare(currentVersion, options: .numeric) == .orderedDescending {
                    if let dmgAsset = release.assets.first(where: { $0.name.hasSuffix(".dmg") }),
                       let downloadURL = URL(string: dmgAsset.browser_download_url) {
                        self.availableUpdateVersion = release.tag_name
                        self.availableUpdateURL = downloadURL
                        self.updateMenuItemTitle("Update to \(release.tag_name) (Available)")
                        self.updateMenuBarIcon()
                        
                        if isUserInitiated {
                            self.promptToUpdate(version: release.tag_name, url: downloadURL)
                        }
                        return
                    }
                }

                self.availableUpdateVersion = nil
                self.availableUpdateURL = nil
                self.updateMenuItemTitle("Check for Updates...")
                self.updateMenuBarIcon()
                if isUserInitiated {
                    self.showAlert(title: "Up to Date", message: "You are running the latest version (\(currentVersion)).")
                }
            }
        }.resume()
    }

    private func updateMenuItemTitle(_ title: String) {
        guard let menu = statusItem.menu, menu.numberOfItems > 0 else { return }
        let decoratedTitle: String
        if title.contains("Available") {
            decoratedTitle = "✨ 🚀 \(title) 🚀 ✨"
        } else if title.contains("Check for Updates") {
            decoratedTitle = "🔄 Check for Updates..."
        } else {
            decoratedTitle = title
        }
        menu.item(at: 0)?.title = decoratedTitle
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.runModal()
    }

    private func promptToUpdate(version: String, url: URL) {
        let alert = NSAlert()
        alert.messageText = "Update Available"
        alert.informativeText = "A new version (\(version)) is available. Would you like to download and install it now?"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Download & Install")
        alert.addButton(withTitle: "Cancel")
        
        if alert.runModal() == .alertFirstButtonReturn {
            downloadAndInstallUpdate(url: url)
        }
    }

    private func downloadAndInstallUpdate(url: URL) {
        isDownloadingUpdate = true
        updateMenuItemTitle("Downloading Update...")

        URLSession.shared.downloadTask(with: url) { [weak self] tempURL, response, error in
            guard let self else { return }
            DispatchQueue.main.async {
                self.isDownloadingUpdate = false
                self.updateMenuItemTitle("Check for Updates...")

                guard let tempURL, error == nil else {
                    self.showAlert(title: "Download Failed", message: "Failed to download the update package.")
                    return
                }

                let fileManager = FileManager.default
                let cacheDir = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first!
                let destinationURL = cacheDir.appendingPathComponent("CodexMenuBarUpdate.dmg")
                
                try? fileManager.removeItem(at: destinationURL)
                do {
                    try fileManager.moveItem(at: tempURL, to: destinationURL)
                    self.installUpdate(dmgURL: destinationURL)
                } catch {
                    self.showAlert(title: "Installation Failed", message: "Failed to prepare the downloaded update for installation.")
                }
            }
        }.resume()
    }

    private func installUpdate(dmgURL: URL) {
        let targetAppPath = Bundle.main.bundlePath
        let dmgPath = dmgURL.path
        let mountPoint = "/tmp/CodexMenuBarMount"
        
        let installScript = """
        (
          sleep 1.0
          hdiutil detach -force "\(mountPoint)" 2>/dev/null || true
          hdiutil attach -nobrowse -readonly -mountpoint "\(mountPoint)" "\(dmgPath)"
          if [ -d "\(mountPoint)/CodexMenuBar.app" ]; then
            rm -rf "\(targetAppPath)"
            cp -R "\(mountPoint)/CodexMenuBar.app" "\(targetAppPath)"
          fi
          hdiutil detach "\(mountPoint)"
          rm -f "\(dmgPath)"
          open "\(targetAppPath)"
        ) &
        """
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", installScript]
        
        do {
            try process.run()
            releaseSingleInstanceLock()
            NSApp.terminate(nil)
        } catch {
            showAlert(title: "Update Failed", message: "Could not launch the auto-updater installer script.")
        }
    }

    private func ensureStatusDirectory() {
        try? FileManager.default.createDirectory(
            at: appSupportDirectory,
            withIntermediateDirectories: true
        )
    }

    @objc private func quit() {
        releaseSingleInstanceLock()
        NSApp.terminate(nil)
    }
}

extension CodexMenuBarApp: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === settingsWindow {
            settingsWindow = nil
        }
    }
}

let app = NSApplication.shared
let delegate = CodexMenuBarApp()
app.delegate = delegate
app.run()

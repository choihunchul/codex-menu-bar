import Foundation

struct ClaudeAPICostState: Sendable {
    var monthUSD: Double?
    var todayUSD: Double?
    var topModels: [(model: String, usd: Double)] = []
    var dataRefreshedAt: Date?
    var observedAt: Date?
    var message: String?
    var isStale = false

    static let empty = ClaudeAPICostState()

    var isConfigured: Bool { message != Self.notConfiguredMessage }
    static let notConfiguredMessage = "Add an Anthropic Admin API key in Settings to show API spend."
}

/// Reads Claude API spend from the Usage and Cost Analytics API
/// (`GET /v1/organizations/analytics/cost`). Requires an Admin API key.
final class ClaudeAPICostReader: @unchecked Sendable {
    static let keyEnvironmentName = "ANTHROPIC_ADMIN_KEY"

    private let home: URL
    private let session: URLSession
    private let lock = NSLock()
    private var suspended = false
    private var activeTask: URLSessionDataTask?

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, session: URLSession = .shared) {
        self.home = home
        self.session = session
    }

    static func keyFileURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".codex-menu-bar/anthropic-admin-key")
    }

    static func readAdminKey(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                             environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let env = environment[keyEnvironmentName]?.trimmingCharacters(in: .whitespacesAndNewlines), !env.isEmpty {
            return env
        }
        guard let raw = try? String(contentsOf: keyFileURL(home: home), encoding: .utf8) else { return nil }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    /// Saves the key with owner-only permissions; an empty value removes it.
    static func saveAdminKey(_ value: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let url = keyFileURL(home: home)
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try Data(key.utf8).write(to: url)
    }

    func setSuspended(_ value: Bool) {
        lock.lock()
        suspended = value
        let task = value ? activeTask : nil
        lock.unlock()
        task?.cancel()
    }

    func read(now: Date = Date()) -> ClaudeAPICostState {
        guard let key = Self.readAdminKey(home: home) else {
            return ClaudeAPICostState(message: ClaudeAPICostState.notConfiguredMessage)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let dayStart = calendar.startOfDay(for: now)
        let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? dayStart

        do {
            let month = try fetchAll(key: key, start: monthStart, groupByModel: true)
            let today = try fetchAll(key: key, start: dayStart, groupByModel: false)
            var byModel: [String: Double] = [:]
            for row in month.rows { byModel[row.model ?? "other", default: 0] += row.cents / 100 }
            let top = byModel.sorted { $0.value > $1.value }.prefix(2).map { (model: $0.key, usd: $0.value) }
            return ClaudeAPICostState(
                monthUSD: month.rows.reduce(0) { $0 + $1.cents } / 100,
                todayUSD: today.rows.reduce(0) { $0 + $1.cents } / 100,
                topModels: Array(top),
                dataRefreshedAt: month.refreshedAt ?? today.refreshedAt,
                observedAt: now,
                message: nil
            )
        } catch let error as CostError {
            return ClaudeAPICostState(message: error.message)
        } catch {
            return ClaudeAPICostState(message: "Claude API spend unavailable.")
        }
    }

    struct CostError: Error { var message: String }

    struct CostPage {
        var rows: [(model: String?, cents: Double)]
        var refreshedAt: Date?
        var nextPage: String?
    }

    private func fetchAll(key: String, start: Date, groupByModel: Bool) throws -> CostPage {
        var result = CostPage(rows: [], refreshedAt: nil, nextPage: nil)
        var page: String?
        for _ in 0..<10 {
            let current = try fetch(key: key, start: start, groupByModel: groupByModel, page: page)
            result.rows += current.rows
            result.refreshedAt = result.refreshedAt ?? current.refreshedAt
            guard let next = current.nextPage else { return result }
            page = next
        }
        return result
    }

    private func fetch(key: String, start: Date, groupByModel: Bool, page: String?) throws -> CostPage {
        let formatter = ISO8601DateFormatter()
        var components = URLComponents(string: "https://api.anthropic.com/v1/organizations/analytics/cost")!
        var items = [URLQueryItem(name: "starting_at", value: formatter.string(from: start)),
                     URLQueryItem(name: "limit", value: "1000")]
        if groupByModel { items.append(URLQueryItem(name: "group_by[]", value: "model")) }
        if let page { items.append(URLQueryItem(name: "page", value: page)) }
        components.queryItems = items
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 15
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("analytics-usage-cost-2026-08-24", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let semaphore = DispatchSemaphore(value: 0)
        let box = URLResultBox()
        lock.lock()
        guard !suspended else {
            lock.unlock()
            throw CostError(message: "Claude API spend refresh paused.")
        }
        let task = session.dataTask(with: request) { data, response, _ in
            box.data = data
            box.response = response
            semaphore.signal()
        }
        activeTask = task
        task.resume()
        lock.unlock()
        let waited = semaphore.wait(timeout: .now() + 20)
        lock.lock()
        activeTask = nil
        lock.unlock()
        guard waited == .success, let http = box.response as? HTTPURLResponse, let data = box.data else {
            task.cancel()
            throw CostError(message: "Claude API spend request failed. Check the network.")
        }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403: throw CostError(message: "Admin API key rejected (HTTP \(http.statusCode)). Use an sk-ant-admin key.")
        case 410: throw CostError(message: "Claude API spend data refreshed mid-read. Try again.")
        case 429: throw CostError(message: "Claude API spend rate limited. Try later.")
        default: throw CostError(message: "Claude API spend unavailable (HTTP \(http.statusCode)).")
        }
        guard let page = Self.decodeCostPage(data) else {
            throw CostError(message: "Claude API spend response could not be read.")
        }
        return page
    }

    static func decodeCostPage(_ data: Data) -> CostPage? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["data"] as? [[String: Any]] else { return nil }
        var result: [(model: String?, cents: Double)] = []
        for row in rows {
            guard let cost = row["cost"] as? [String: Any] else { continue }
            let amount: Double?
            if let text = cost["amount"] as? String { amount = Double(text) }
            else { amount = (cost["amount"] as? NSNumber)?.doubleValue }
            guard let amount, amount.isFinite else { continue }
            let model = (row["group"] as? [String: Any])?["model"] as? String
            result.append((model: model, cents: amount))
        }
        let refreshed = (json["data_refreshed_at"] as? String).flatMap { value -> Date? in
            let formatter = ISO8601DateFormatter()
            if let date = formatter.date(from: value) { return date }
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter.date(from: value)
        }
        let hasMore = json["has_more"] as? Bool ?? false
        return CostPage(rows: result, refreshedAt: refreshed, nextPage: hasMore ? json["next_page"] as? String : nil)
    }
}

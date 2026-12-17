import Foundation
import Testing
@testable import CodexMenuBar

@Suite("Claude token renewal", .serialized)
struct ClaudeTokenRefreshTests {
    private static let expired = Data(#"{"other":{"keep":true},"claudeAiOauth":{"accessToken":"old","refreshToken":"refresh-old","expiresAt":1,"subscriptionType":"max","scopes":["user:profile"]}}"#.utf8)
    private static let renewed = Data(#"{"access_token":"new","refresh_token":"refresh-new","expires_in":3600,"scope":"user:profile"}"#.utf8)
    private static let quotas = Data(#"{"five_hour":{"utilization":7},"seven_day":{"utilization":2}}"#.utf8)

    @Test("Renews an expired Keychain login and persists rotation before reading quotas")
    func keychainRenewal() throws {
        let store = Store(Self.expired)
        let session = makeSession { request in
            if request.url?.path == "/v1/oauth/token" {
                #expect(request.httpMethod == "POST")
                let body = try #require(try JSONSerialization.jsonObject(with: requestBody(request)) as? [String: String])
                #expect(body["grant_type"] == "refresh_token")
                #expect(body["refresh_token"] == "refresh-old")
                #expect(body["client_id"] == "9d1c250a-e61b-44d9-88ed-5944d1962f5e")
                return (200, Self.renewed)
            }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer new")
            #expect(ClaudeLimitReader.decodeCredentials(from: store.read())?.refreshToken == "refresh-new")
            return (200, Self.quotas)
        }
        defer { session.invalidateAndCancel() }
        let reader = makeReader(session, store)
        assertSuccess(reader.readLatest())
        // A second poll must reuse the saved token, without another exchange.
        assertSuccess(reader.readLatest())
        #expect(store.writes == 1)
        #expect(store.prompted == false)
        let json = try #require(try JSONSerialization.jsonObject(with: store.read()) as? [String: Any])
        #expect((json["other"] as? [String: Bool])?["keep"] == true)
        #expect((json["claudeAiOauth"] as? [String: Any])?["subscriptionType"] as? String == "max")
    }

    @Test("HTTP 401 retries once with a renewed token; fresh logins skip renewal")
    func unauthorizedRetry() throws {
        let fresh = try ClaudeLimitReader.mergingRefresh(
            Data(#"{"access_token":"old","expires_in":3600}"#.utf8), into: Self.expired)
        let store = Store(fresh)
        let session = makeSession { request in
            if request.url?.path == "/v1/oauth/token" { return (200, Self.renewed) }
            return request.value(forHTTPHeaderField: "Authorization") == "Bearer old"
                ? (401, Data()) : (200, Self.quotas)
        }
        defer { session.invalidateAndCancel() }
        assertSuccess(makeReader(session, store).readLatest())
        #expect(store.writes == 1)
    }

    @Test("Rejected refresh tokens stop without overwriting the saved login")
    func rejectedRenewal() {
        let store = Store(Self.expired)
        let session = makeSession { request in
            #expect(request.url?.path == "/v1/oauth/token")
            return (400, Data(#"{"error":"invalid_grant"}"#.utf8))
        }
        defer { session.invalidateAndCancel() }
        switch makeReader(session, store).readLatest() {
        case .success: Issue.record("Rejected refresh must not return quotas")
        case .failure(let message, _): #expect(message.contains("Sign in again"))
        }
        #expect(store.writes == 0)
        #expect(store.read() == Self.expired)
    }

    @Test("A renewed token rejected by the usage endpoint does not cause a renewal loop")
    func boundedRetry() {
        let store = Store(Self.expired)
        let session = makeSession { request in
            request.url?.path == "/v1/oauth/token" ? (200, Self.renewed) : (401, Data())
        }
        defer { session.invalidateAndCancel() }
        switch makeReader(session, store).readLatest() {
        case .success: Issue.record("Rejected access token must not return usage")
        case .failure(let message, let identity):
            #expect(message.contains("access denied"))
            #expect(identity == nil)
        }
        #expect(store.writes == 1)
    }

    @Test("Sleep cancels an in-flight token exchange without updating credentials")
    func sleepDuringRenewal() async {
        let store = Store(Self.expired)
        let started = DispatchSemaphore(value: 0)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SleepingRenewalProtocol.self]
        SleepingRenewalProtocol.started = started
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let reader = makeReader(session, store)
        let task = Task.detached { reader.readLatest() }
        let didStart = await Task.detached { waitForStart(started) }.value
        #expect(didStart)
        reader.setSuspended(true)
        switch await task.value {
        case .success: Issue.record("Suspended exchange must not return usage")
        case .failure: break
        }
        #expect(store.writes == 0)
        #expect(store.read() == Self.expired)
    }

    @Test("A login changed during renewal is preserved and used")
    func concurrentLogin() throws {
        let store = Store(Self.expired)
        let other = try ClaudeLimitReader.mergingRefresh(
            Data(#"{"access_token":"other-account","refresh_token":"other-refresh","expires_in":3600}"#.utf8), into: Self.expired)
        let session = makeSession { request in
            if request.url?.path == "/v1/oauth/token" {
                store.replace(other)
                return (200, Self.renewed)
            }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer other-account")
            return (200, Self.quotas)
        }
        defer { session.invalidateAndCancel() }
        assertSuccess(makeReader(session, store).readLatest())
        #expect(store.writes == 0)
        #expect(store.read() == other)
    }

    @Test("File logins renew in place with private permissions")
    func fileRenewal() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(".credentials.json")
        try Self.expired.write(to: file)
        let session = makeSession { request in
            request.url?.path == "/v1/oauth/token" ? (200, Self.renewed) : (200, Self.quotas)
        }
        defer { session.invalidateAndCancel() }
        let reader = ClaudeLimitReader(home: home, session: session,
            keychainRead: { _, _, _ in (nil, -25300) },
            keychainWrite: { _, _, _ in Issue.record("Must save to original file"); return -1 })
        assertSuccess(reader.readLatest())
        #expect(ClaudeLimitReader.decodeCredentials(from: try Data(contentsOf: file))?.refreshToken == "refresh-new")
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
    }

    @Test("Malformed renewal responses cannot replace credentials; absent rotation keeps refresh token")
    func responseValidation() throws {
        for response in [#"{}"#, #"{"access_token":"new","expires_in":true}"#,
                         #"{"access_token":"new","expires_in":-1}"#,
                         #"{"access_token":"new","expires_in":3600,"refresh_token":""}"#] {
            #expect(throws: (any Error).self) {
                try ClaudeLimitReader.mergingRefresh(Data(response.utf8), into: Self.expired)
            }
        }
        let merged = try ClaudeLimitReader.mergingRefresh(
            Data(#"{"access_token":"new","expires_in":3600,"refresh_token_expires_in":7200}"#.utf8), into: Self.expired,
            now: Date(timeIntervalSince1970: 100))
        let credentials = try #require(ClaudeLimitReader.decodeCredentials(from: merged))
        #expect(credentials.refreshToken == "refresh-old")
        #expect(credentials.expiresAt == 3_700_000)
        let json = try #require(try JSONSerialization.jsonObject(with: merged) as? [String: Any])
        #expect((json["claudeAiOauth"] as? [String: Any])?["refreshTokenExpiresAt"] as? Double == 7_300_000)
    }

    private func makeReader(_ session: URLSession, _ store: Store) -> ClaudeLimitReader {
        ClaudeLimitReader(home: URL(fileURLWithPath: "/nonexistent"), session: session,
            keychainRead: { _, _, prompt in store.markPrompt(prompt); return (store.read(), 0) },
            keychainWrite: { _, data, prompt in store.markPrompt(prompt); store.save(data); return 0 },
            allowSharedKeychainRenewal: true)
    }

    @Test("Shared Keychain renewal is disabled before any token exchange")
    func sharedKeychainSafety() {
        let store = Store(Self.expired)
        let session = makeSession { _ in
            Issue.record("Must not exchange tokens when shared Keychain persistence is disabled")
            return (500, Data())
        }
        defer { session.invalidateAndCancel() }
        let reader = ClaudeLimitReader(home: URL(fileURLWithPath: "/nonexistent"), session: session,
            keychainRead: { _, _, _ in (store.read(), 0) },
            keychainWrite: { _, _, _ in Issue.record("Must not modify shared credentials"); return -1 })
        switch reader.readLatest() {
        case .success: Issue.record("Expired shared credentials must require renewal in Claude Code")
        case .failure(let message, _): #expect(message.contains("Open Claude Code"))
        }
        #expect(store.read() == Self.expired)
    }

    private func waitForStart(_ semaphore: DispatchSemaphore) -> Bool {
        semaphore.wait(timeout: .now() + 2) == .success
    }

    private func assertSuccess(_ result: ClaudeLimitReadResult) {
        switch result {
        case .success(let state):
            #expect(state.sourceName == "Claude Code")
            #expect(state.limits.first?.bucket.usedPercent == 7)
        case .failure(let message, _): Issue.record("Expected quotas: \(message)")
        }
    }

    private func makeSession(_ handler: @escaping @Sendable (URLRequest) throws -> (Int, Data)) -> URLSession {
        RenewalProtocol.handler.set(handler)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RenewalProtocol.self]
        return URLSession(configuration: config)
    }

    private func requestBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var body = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            body.append(contentsOf: buffer.prefix(count))
        }
        return body
    }

    private final class Store: @unchecked Sendable {
        private let lock = NSLock()
        private var data: Data
        private(set) var writes = 0
        private(set) var prompted = false
        init(_ data: Data) { self.data = data }
        func read() -> Data { lock.lock(); defer { lock.unlock() }; return data }
        func replace(_ value: Data) { lock.lock(); defer { lock.unlock() }; data = value }
        func save(_ value: Data) { lock.lock(); defer { lock.unlock() }; data = value; writes += 1 }
        func markPrompt(_ value: Bool) { lock.lock(); defer { lock.unlock() }; prompted = prompted || value }
    }
}

private final class SleepingRenewalProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var started: DispatchSemaphore?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.started?.signal() }
    override func stopLoading() {}
}

private final class RenewalProtocol: URLProtocol, @unchecked Sendable {
    final class Handler: @unchecked Sendable {
        private let lock = NSLock()
        private var value: (@Sendable (URLRequest) throws -> (Int, Data))?
        func set(_ value: @escaping @Sendable (URLRequest) throws -> (Int, Data)) {
            lock.lock(); defer { lock.unlock() }; self.value = value
        }
        func get() -> (@Sendable (URLRequest) throws -> (Int, Data))? {
            lock.lock(); defer { lock.unlock() }; return value
        }
    }
    static let handler = Handler()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let handle = try #require(Self.handler.get())
            let (status, data) = try handle(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

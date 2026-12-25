// Ported from PhoneBox, MIT licence: see LICENSE-PhoneBox.
import Foundation

/// Claude's usage, asked from Anthropic with Claude Code's own token. Every request counts against the account, so it
/// asks only while an iPad wants it, keeps its distance after a failure, and never sends a token it knows to be bad.
public actor ClaudeUsage {
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    static let wantedFor: TimeInterval = 600
    static let healthyWait: TimeInterval = 300
    static let longestWait: TimeInterval = 3605
    static let tokenRecheck: TimeInterval = 60
    static let refusedRetry: TimeInterval = 1800

    static let noCliSignIn = "No Claude Code sign-in here; Claude Desktop doesn't share its own. Run claude to sign in"
    static let expiredMessage = "Token expired; it will refresh when Claude Code runs"
    static let refusedMessage = "Anthropic did not accept the sign-in; it will refresh when Claude Code runs"
    static let checkingMessage = "Checking Claude usage"

    /// What outlives a restart: the last good reading and the schedule. No token, only a digest of a refused one.
    private struct Stored: Codable {
        var reading: QuotaProvider?
        var nextAt: Date
        var failures: Int
        var error: String?
        var refused: String?
        var refusedAt: Date?
    }

    private let credentials: ClaudeCredentials
    private let fetch: Fetch
    private let cache: URL?
    private let now: @Sendable () -> Date

    private var reading: QuotaProvider?
    private var checked = false
    private var askedAt: Date?
    private var nextAt = Date.distantPast
    private var credentialsReadAt = Date.distantPast
    private var failures = 0
    private var refused: String?
    private var refusedAt = Date.distantPast
    private var awaitingToken = false
    private var busy = false

    public init(credentials: ClaudeCredentials, cache: URL?, fetch: @escaping Fetch,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.credentials = credentials
        self.cache = cache
        self.fetch = fetch
        self.now = now
        guard let cache, let data = try? Data(contentsOf: cache),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        reading = stored.reading
        nextAt = stored.nextAt
        if let updated = stored.reading?.updatedAt {
            nextAt = max(nextAt, Date(timeIntervalSince1970: Double(updated) / 1000 + Self.healthyWait))
        }
        failures = stored.failures
        refused = stored.refused
        refusedAt = stored.refusedAt ?? .distantPast
        if let error = stored.error {
            reading = Self.keep(reading, plan: reading?.plan ?? "Claude", error: error)
        }
    }

    public var answer: QuotaAnswer {
        if let reading { return QuotaAnswer(providers: [reading], overview: nil) }
        if checked { return QuotaAnswer(providers: [], overview: nil) }
        return QuotaAnswer(providers: [QuotaProvider(plan: "Claude", limits: [], updatedAt: nil, error: Self.checkingMessage)],
                           overview: nil)
    }

    /// An iPad asks: what is known now, and a check on its way if one is due.
    public func ask() -> QuotaAnswer {
        askedAt = now()
        Task { await tick() }
        return answer
    }

    /// Keeps checking on schedule while an iPad has asked lately.
    public func run() async {
        while !Task.isCancelled {
            await tick()
            try? await Task.sleep(for: .seconds(30))
        }
    }

    /// One step: does nothing unless an iPad asked lately and a check is due.
    func tick() async {
        let time = now()
        guard !busy, let askedAt, time.timeIntervalSince(askedAt) < Self.wantedFor else { return }
        // a clock set back must not hold the schedule up for as long as it moved
        if nextAt.timeIntervalSince(time) > Self.longestWait { nextAt = time + Self.longestWait }
        if credentialsReadAt > time { credentialsReadAt = .distantPast }
        if awaitingToken ? time.timeIntervalSince(credentialsReadAt) < Self.tokenRecheck : time < nextAt { return }
        busy = true
        defer { busy = false }
        credentialsReadAt = time
        await check(time)
    }

    private func check(_ time: Date) async {
        guard let json = await credentials.load(nowMs: Self.ms(time)) else {
            // Claude Code is not set up here
            reading = nil
            checked = true
            awaitingToken = false
            nextAt = time + Self.healthyWait
            return
        }
        checked = true
        guard let oauth = ClaudeCredentials.object(json)?["claudeAiOauth"] as? [String: Any] else {
            reading = Self.keep(reading, plan: "Claude", error: "Not signed in to Claude Code")
            awaitingToken = true
            return
        }
        let plan = ClaudeLimits.plan(subscription: oauth["subscriptionType"] as? String,
                                     tier: oauth["rateLimitTier"] as? String)
        let token = oauth["accessToken"] as? String ?? ""
        let expires = (oauth["expiresAt"] as? NSNumber)?.int64Value ?? 0
        let digest = String(Secrets.sha256Hex(Data(token.utf8)).prefix(16))

        var wait: String?
        let sinceRefusal = time.timeIntervalSince(refusedAt)
        if token.isEmpty {
            wait = Self.noCliSignIn
        } else if expires > 0 && expires - Self.ms(time) < ClaudeCredentials.expiryMarginMs {
            wait = Self.expiredMessage
        } else if digest == refused && sinceRefusal >= 0 && sinceRefusal < Self.refusedRetry {
            wait = Self.refusedMessage
        }
        awaitingToken = wait != nil
        if let wait {
            reading = Self.keep(reading, plan: plan, error: wait)
            return
        }
        if time < nextAt { return }
        await request(token: token, plan: plan, digest: digest, sentAt: time)
        save()
    }

    static func usageRequest(token: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        request.timeoutInterval = 15
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // nothing that names this Mac, its user or this project
        request.setValue("usage-reader/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        return request
    }

    private func request(token: String, plan: String, digest: String, sentAt: Date) async {
        let data: Data, response: HTTPURLResponse
        do {
            (data, response) = try await fetch(Self.usageRequest(token: token))
        } catch {
            fail(plan, "Could not reach Anthropic", from: sentAt)
            return
        }
        switch response.statusCode {
        case 429, 503:
            let wait = Self.retryAfter(response.value(forHTTPHeaderField: "Retry-After"), now: now()) ?? Self.healthyWait
            // a Retry-After counts from the answer, not from when the request went out
            failures += 1
            nextAt = now() + Self.delay(failures: failures, retryAfter: wait)
            let at = nextAt.formatted(date: .omitted, time: .shortened)
            reading = Self.keep(reading, plan: plan, error: "Anthropic is limiting quota checks; trying again at \(at)")
        case 401:
            refused = digest
            refusedAt = sentAt
            awaitingToken = true
            nextAt = sentAt + Self.tokenRecheck
            reading = Self.keep(reading, plan: plan, error: Self.refusedMessage)
        case 200..<300:
            let limits = ClaudeLimits.parse(data)
            guard !limits.isEmpty else {
                fail(plan, "Anthropic sent a quota reply this version doesn't recognize", from: sentAt)
                return
            }
            failures = 0
            nextAt = now() + Self.healthyWait
            reading = QuotaProvider(plan: plan, limits: limits, updatedAt: Self.ms(sentAt), error: nil)
        default:
            fail(plan, "Could not fetch quota (HTTP \(response.statusCode))", from: sentAt)
        }
    }

    private func fail(_ plan: String, _ message: String, from: Date) {
        failures += 1
        nextAt = from + Self.delay(failures: failures, retryAfter: nil)
        reading = Self.keep(reading, plan: plan, error: message)
    }

    private func save() {
        guard let cache else { return }
        // the reading without its error: that is kept beside it
        var good = reading
        good?.error = nil
        if good?.limits.isEmpty == true { good = nil }
        let stored = Stored(reading: good, nextAt: nextAt, failures: failures, error: reading?.error,
                            refused: refused, refusedAt: refused == nil ? nil : refusedAt)
        guard let data = try? JSONEncoder().encode(stored) else { return }
        try? PrivateFile.prepare(directory: cache.deletingLastPathComponent())
        try? PrivateFile.write(data, to: cache)
    }

    /// On an error the last good values stay, with the error beside them.
    private static func keep(_ previous: QuotaProvider?, plan: String, error: String) -> QuotaProvider {
        if var previous, !previous.limits.isEmpty {
            previous.plan = plan
            previous.error = error
            return previous
        }
        return QuotaProvider(plan: plan, limits: [], updatedAt: nil, error: error)
    }

    /// After a failure 1, 2, 4 … minutes, at most 15, and never sooner than a Retry-After (at most an hour).
    static func delay(failures: Int, retryAfter: TimeInterval?) -> TimeInterval {
        let backoff = min(15, pow(2, Double(min(10, max(1, failures)) - 1))) * 60
        guard let retryAfter else { return backoff }
        // a little past the server's time
        return max(backoff, min(3600, max(0, retryAfter)) + 5)
    }

    /// Seconds, or an HTTP date.
    static func retryAfter(_ header: String?, now: Date) -> TimeInterval? {
        guard let text = header?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if text.utf8.allSatisfy({ (48...57).contains($0) }) { return Double(text) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text).map { max(0, $0.timeIntervalSince(now)) }
    }

    private static func ms(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }
}

/// The request to Anthropic. No cookies, no cache, and no redirect is followed, so the token goes to that one address.
public final class UsageTransport: NSObject, URLSessionTaskDelegate, Sendable {
    public static let fetch: ClaudeUsage.Fetch = { request in
        let session = URLSession(configuration: .ephemeral, delegate: UsageTransport(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

import XCTest
@testable import HelperKit

final class ClaudeUsageTests: XCTestCase {
    private let clock = Box(Date(timeIntervalSince1970: 1_800_000_000))
    private let sent = Box<[String]>([])
    private let answers = Box<[(Int, String, [String: String])]>([])
    private let keychain = Box<String?>(nil)
    private let commands = Box<[[String]]>([])
    private var directory: URL!

    override func setUpWithError() throws {
        directory = temporaryDirectory(self)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private var credentialsFile: URL { directory.appendingPathComponent("credentials.json") }
    private var cacheFile: URL { directory.appendingPathComponent("usage.json") }

    private func signIn(_ token: String, expiresIn: TimeInterval = 7200) -> String {
        let expires = Int64((clock.value.timeIntervalSince1970 + expiresIn) * 1000)
        return #"{"claudeAiOauth":{"accessToken":"\#(token)","expiresAt":\#(expires),"subscriptionType":"max","rateLimitTier":"default_claude_max_20x"}}"#
    }

    private func write(_ text: String) {
        try? Data(text.utf8).write(to: credentialsFile)
    }

    private func credentials() -> ClaudeCredentials {
        let keychain = keychain, commands = commands
        return ClaudeCredentials(file: credentialsFile, user: "someone", security: { arguments in
            commands.update { $0.append(arguments) }
            return keychain.value.map { $0 + "\n" }
        })
    }

    private func usage() -> ClaudeUsage {
        let clock = clock, sent = sent, answers = answers
        return ClaudeUsage(credentials: credentials(), cache: cacheFile, fetch: { request in
            sent.update { $0.append(request.value(forHTTPHeaderField: "Authorization") ?? "") }
            let next = answers.update { $0.isEmpty ? nil : $0.removeFirst() }
            guard let next else { throw URLError(.notConnectedToInternet) }
            return (Data(next.1.utf8), HTTPURLResponse(url: request.url!, statusCode: next.0, httpVersion: nil,
                                                       headerFields: next.2)!)
        }, now: { clock.value })
    }

    private let good = #"""
    {"limits":[{"kind":"session","percent":42.5,"resets_at":"2027-01-15T10:00:00.123456+00:00","severity":"normal"},
    {"kind":"weekly_all","percent":80,"resets_at":"2027-01-20T00:00:00Z","severity":"warning"},
    {"kind":"weekly_scoped","percent":5,"scope":{"model":{"display_name":"Opus"}}}]}
    """#

    private func ok() -> (Int, String, [String: String]) { (200, good, [:]) }

    /// Asks as the iPad does, then waits out the check it started and runs one more step.
    private func ask(_ usage: ClaudeUsage) async {
        _ = await usage.ask()
        try? await Task.sleep(for: .milliseconds(20))
        await usage.tick()
    }

    private func advance(_ seconds: TimeInterval) { clock.value += seconds }

    func testParsing() {
        let limits = ClaudeLimits.parse(Data(good.utf8))
        XCTAssertEqual(limits.map(\.label), ["5-hour session", "Weekly", "Weekly · Opus"])
        XCTAssertEqual(limits.map(\.percent), [42.5, 80, 5])
        XCTAssertEqual(limits.map(\.windowSec), [18_000, 604_800, 604_800])
        XCTAssertEqual(limits.map(\.severity), ["normal", "warning", "normal"])
        XCTAssertEqual(limits[0].resetsAt, 1_800_007_200_123)
        XCTAssertNil(limits[2].resetsAt)
        let old = ClaudeLimits.parse(Data(#"{"five_hour":{"utilization":3},"seven_day":{"utilization":4}}"#.utf8))
        XCTAssertEqual(old.map(\.label), ["5-hour session", "Weekly"])
        let spend = ClaudeLimits.parse(Data(#"{"spend":{"used":{"amount_minor":900},"limit":{"amount_minor":1000}}}"#.utf8))
        XCTAssertEqual(spend.map(\.percent), [90])
        XCTAssertEqual(spend.map(\.severity), ["warning"])
        XCTAssertEqual(ClaudeLimits.parse(Data("<html>".utf8)), [])
        XCTAssertEqual(ClaudeLimits.plan(subscription: "max", tier: "default_claude_max_20x"), "Max · Max 20x")
        XCTAssertEqual(ClaudeLimits.plan(subscription: "pro", tier: nil), "Pro")
        XCTAssertEqual(ClaudeLimits.plan(subscription: nil, tier: nil), "Claude")
    }

    func testNoRequestUnlessAnIPadAsks() async {
        write(signIn("t1"))
        let usage = usage()
        await usage.tick()
        XCTAssertEqual(sent.value, [])
        XCTAssertEqual(commands.value, [])
        answers.value = [ok(), ok()]
        await ask(usage)
        XCTAssertEqual(sent.value, ["Bearer t1"])
        advance(601)
        await usage.tick()
        XCTAssertEqual(sent.value.count, 1, "nobody asked for ten minutes")
    }

    func testEveryFiveMinutesAfterASuccess() async {
        write(signIn("t1"))
        answers.value = [ok(), ok()]
        let usage = usage()
        await ask(usage)
        let answer = await usage.answer
        XCTAssertEqual(answer.providers.first?.plan, "Max · Max 20x")
        XCTAssertEqual(answer.providers.first?.updatedAt, 1_800_000_000_000)
        XCTAssertNil(answer.providers.first?.error)
        advance(299)
        await ask(usage)
        XCTAssertEqual(sent.value.count, 1)
        advance(1)
        await ask(usage)
        XCTAssertEqual(sent.value.count, 2)
    }

    func testTheDelays() {
        XCTAssertEqual((1...6).map { ClaudeUsage.delay(failures: $0, retryAfter: nil) / 60 }, [1, 2, 4, 8, 15, 15])
        XCTAssertEqual(ClaudeUsage.delay(failures: 1, retryAfter: 600), 605)
        XCTAssertEqual(ClaudeUsage.delay(failures: 5, retryAfter: 10), 900)
        XCTAssertEqual(ClaudeUsage.delay(failures: 1, retryAfter: 100_000), 3605)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(ClaudeUsage.retryAfter("120", now: now), 120)
        XCTAssertEqual(ClaudeUsage.retryAfter("Fri, 15 Jan 2027 08:01:00 GMT", now: now), 60)
        XCTAssertNil(ClaudeUsage.retryAfter("soon", now: now))
        XCTAssertNil(ClaudeUsage.retryAfter(nil, now: now))
    }

    func testFailuresBackOffAndKeepTheLastReading() async {
        write(signIn("t1", expiresIn: 86_400))
        answers.value = [ok(), (500, "", [:]), (200, "{}", [:])]
        let usage = usage()
        await ask(usage)
        advance(300)
        await ask(usage)
        var provider = await usage.answer.providers.first
        XCTAssertEqual(provider?.error, "Could not fetch quota (HTTP 500)")
        XCTAssertEqual(provider?.limits.count, 3)
        advance(59)
        await ask(usage)
        XCTAssertEqual(sent.value.count, 2)
        advance(1)
        await ask(usage)
        XCTAssertEqual(sent.value.count, 3)
        provider = await usage.answer.providers.first
        XCTAssertEqual(provider?.error, "Anthropic sent a quota reply this version doesn't recognize")
        advance(119)
        await ask(usage)
        XCTAssertEqual(sent.value.count, 3)
        advance(1)
        await ask(usage)
        XCTAssertEqual(sent.value.count, 4)
        provider = await usage.answer.providers.first
        XCTAssertEqual(provider?.error, "Could not reach Anthropic")
        XCTAssertEqual(provider?.limits.count, 3)
    }

    func testRetryAfterIsKeptEvenOverARestart() async {
        write(signIn("t1"))
        answers.value = [(429, "", ["Retry-After": "900"]), ok()]
        var first: ClaudeUsage? = usage()
        await ask(first!)
        advance(600)
        await ask(first!)
        XCTAssertEqual(sent.value.count, 1)
        first = nil
        let second = usage()
        await ask(second)
        advance(300)
        await ask(second)
        XCTAssertEqual(sent.value.count, 1, "900 s and a little more")
        advance(6)
        await ask(second)
        XCTAssertEqual(sent.value.count, 2)
    }

    func testARestartAsksNoSoonerAndShowsTheReading() async throws {
        write(signIn("t1"))
        answers.value = [ok(), ok()]
        await ask(usage())
        advance(200)
        let second = usage()
        let kept = await second.answer
        XCTAssertEqual(kept.providers.first?.limits.count, 3)
        await ask(second)
        XCTAssertEqual(sent.value.count, 1)
        advance(100)
        await ask(second)
        XCTAssertEqual(sent.value.count, 2)
        let text = try String(contentsOf: cacheFile, encoding: .utf8)
        XCTAssertFalse(text.contains("t1\""), "no token on disk")
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: cacheFile.path))[.posixPermissions] as? Int, 0o600)
    }

    func testARefusedTokenWaitsForANewOneOrHalfAnHour() async {
        write(signIn("t1", expiresIn: 86_400))
        answers.value = [(401, "", [:]), (401, "", [:]), ok()]
        let usage = usage()
        await ask(usage)
        for _ in 0..<5 {
            advance(300)
            await ask(usage)
        }
        XCTAssertEqual(sent.value, ["Bearer t1"])
        let error = await usage.answer.providers.first?.error
        XCTAssertEqual(error, ClaudeUsage.refusedMessage)
        await ask(self.usage())
        XCTAssertEqual(sent.value.count, 1, "nor after a restart")
        advance(300)
        await ask(usage)
        XCTAssertEqual(sent.value, ["Bearer t1", "Bearer t1"], "after 30 minutes")
        write(signIn("t2"))
        advance(60)
        await ask(usage)
        XCTAssertEqual(sent.value.last, "Bearer t2")
    }

    func testAnExpiredTokenIsNeverSent() async {
        write(signIn("old", expiresIn: 30))
        let usage = usage()
        await ask(usage)
        XCTAssertEqual(sent.value, [])
        let error = await usage.answer.providers.first?.error
        XCTAssertEqual(error, ClaudeUsage.expiredMessage)
    }

    func testTheKeychainItemWhenTheFileIsStaleOrMissing() async {
        write(signIn("stale", expiresIn: -10))
        keychain.value = signIn("renewed")
        answers.value = [ok()]
        await ask(usage())
        XCTAssertEqual(sent.value, ["Bearer renewed"])
        XCTAssertEqual(commands.value, [["find-generic-password", "-s", "Claude Code-credentials", "-a", "someone", "-w"]])
    }

    func testNoSignInMeansNoCard() async {
        let usage = usage()
        let before = await usage.answer
        XCTAssertEqual(before.providers.first?.error, ClaudeUsage.checkingMessage)
        await ask(usage)
        let after = await usage.answer
        XCTAssertEqual(after.providers, [])
        XCTAssertEqual(commands.value.count, 2, "the user's own item, then any")
        XCTAssertEqual(sent.value, [])
    }

    func testTheRequest() {
        let request = ClaudeUsage.usageRequest(token: "abc")
        XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/api/oauth/usage")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-beta"), "oauth-2025-04-20")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "usage-reader/1.0")
    }

    func testTheLaterSignInWins() {
        func at(_ expiry: Int) -> String { #"{"claudeAiOauth":{"accessToken":"a","expiresAt":\#(expiry)}}"# }
        XCTAssertEqual(ClaudeCredentials.pick(file: at(1), keychain: at(2)), at(2))
        XCTAssertEqual(ClaudeCredentials.pick(file: at(3), keychain: at(2)), at(3))
        XCTAssertEqual(ClaudeCredentials.pick(file: nil, keychain: at(2)), at(2))
        XCTAssertEqual(ClaudeCredentials.pick(file: at(1), keychain: "{}"), at(1))
        XCTAssertEqual(ClaudeCredentials.pick(file: nil, keychain: "{}"), "{}")
        XCTAssertNil(ClaudeCredentials.pick(file: nil, keychain: nil))
    }
}

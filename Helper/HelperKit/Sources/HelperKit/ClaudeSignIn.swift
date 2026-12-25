// Ported from PhoneBox, MIT licence: see LICENSE-PhoneBox.
import Foundation

/// Claude Code's own sign-in, read only: from its credentials file, else from the keychain item through
/// `/usr/bin/security`. Nothing here is ever stored or logged.
public struct ClaudeCredentials: Sendable {
    static let service = "Claude Code-credentials"
    /// a token this close to expiry would be refused on the way
    static let expiryMarginMs: Int64 = 60_000

    let file: URL
    let user: String
    /// runs `security` with these arguments
    let security: @Sendable ([String]) async -> String?

    public init(file: URL, user: String, security: @escaping @Sendable ([String]) async -> String?) {
        self.file = file
        self.user = user
        self.security = security
    }

    public static func live() -> ClaudeCredentials {
        ClaudeCredentials(
            file: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/.credentials.json"),
            user: NSUserName(),
            security: { await ProcessRunner.run("/usr/bin/security", $0, timeout: 10) })
    }

    /// The sign-in to use, or nil when Claude Code is not set up here.
    func load(nowMs: Int64) async -> String? {
        let text = try? String(contentsOf: file, encoding: .utf8)
        if let text, let expiry = Self.expiry(text), expiry == 0 || expiry - nowMs >= Self.expiryMarginMs {
            return text
        }
        // no file, or its token is missing or expired: a stale file must not hide a renewed keychain sign-in
        return Self.pick(file: text, keychain: await keychain())
    }

    /// The user's own item first: another with the same service can exist under another account, holding only other
    /// sign-ins.
    private func keychain() async -> String? {
        var found = user.isEmpty ? nil : await security(["find-generic-password", "-s", Self.service, "-a", user, "-w"])
        if found?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            found = await security(["find-generic-password", "-s", Self.service, "-w"])
        }
        let text = found?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    static func object(_ json: String?) -> [String: Any]? {
        guard let json else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }

    /// The expiry of a sign-in with an access token (0 when it has none), or nil without one.
    static func expiry(_ json: String?) -> Int64? {
        guard let oauth = object(json)?["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else { return nil }
        return (oauth["expiresAt"] as? NSNumber)?.int64Value ?? 0
    }

    /// Of the file and the keychain item, the sign-in whose token expires later.
    static func pick(file: String?, keychain: String?) -> String? {
        let fileExpiry = expiry(file)
        guard let keychainExpiry = expiry(keychain) else {
            return (file?.isEmpty ?? true) && object(keychain) != nil ? keychain : file
        }
        guard let fileExpiry else { return keychain }
        // 0 is "no expiry given": it is never later than a known one, and a known one never beats it
        if fileExpiry == 0 { return file }
        return keychainExpiry == 0 || keychainExpiry > fileExpiry ? keychain : file
    }
}

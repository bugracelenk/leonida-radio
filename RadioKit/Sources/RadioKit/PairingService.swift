// Ported from PhoneBox (Pairing/PairingService.swift), MIT licence: see LICENSE-PhoneBox.
import Foundation

public enum PairingError: LocalizedError, Equatable {
    case unreachable(computer: String, hosts: [String])
    case codeRejected(computer: String)
    case badAnswer(computer: String, status: Int)
    case wrongCertificate(computer: String)
    case malformedAnswer(computer: String)

    public var errorDescription: String? {
        switch self {
        case let .unreachable(computer, hosts):
            return "Could not reach \(computer) at \(hosts.joined(separator: ", ")). Check that the computer is on the same Wi-Fi or Tailscale network, that Wi-Fi pairing is switched on, and that iPadOS allowed Leonida Radio to use the local network."
        case let .codeRejected(computer):
            return "\(computer) refused the one-time pairing code. A code works once and expires after five minutes; start pairing again on the computer."
        case let .badAnswer(computer, status):
            return "\(computer) answered with an unexpected status (\(status))."
        case .wrongCertificate:
            return "The computer's certificate does not match the fingerprint in the pairing link, so Leonida Radio did not trust it and did not save a token. Start again from the computer's QR code."
        case let .malformedAnswer(computer):
            return "\(computer) sent an incomplete pairing answer, so nothing was saved."
        }
    }
}

/// Trades the QR link's one-time code for the agent's Wi-Fi token over TLS pinned to the link's fingerprint.
///
/// The pin is checked while the TLS connection is made, before the request body (the code) is sent. The answer's
/// fingerprint is checked again before the token is returned, so a token is only stored for the certificate the
/// user confirmed. `X-PhoneBox-App` is never sent: the agent would take this app for a panel that can show
/// permission prompts.
public struct PairingService: Sendable {
    private let deviceID: String
    private let model: String
    private let factory: SessionFactory

    public init(deviceID: String, model: String, session factory: @escaping SessionFactory = MacClient.pinnedSessions) {
        self.deviceID = deviceID
        self.model = model
        self.factory = factory
    }

    public func claim(link: PairLink) async throws -> PairedMac {
        let pinned = factory(link.fingerprint, 8)
        defer { pinned.invalidate() }

        var failure = PairingError.unreachable(computer: link.computerName, hosts: link.hosts)

        for host in link.hosts {
            guard let url = URL(string: "https://\(host):\(link.port)/api/pair/claim") else { continue }

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 8
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("ios", forHTTPHeaderField: "X-PhoneBox-Platform")
            request.setValue(deviceID, forHTTPHeaderField: "X-PhoneBox-Device")
            request.setValue(model, forHTTPHeaderField: "X-PhoneBox-Model")
            request.httpBody = JSON.object(["code": .string(link.code)]).data

            let mismatches = pinned.certificateMismatches
            let data: Data, response: HTTPURLResponse
            do {
                (data, response) = try await pinned.send(request)
            } catch {
                failure = pinned.certificateMismatches > mismatches
                    ? .wrongCertificate(computer: link.computerName)
                    : .unreachable(computer: link.computerName, hosts: link.hosts)
                continue
            }

            if response.statusCode == 403 {
                throw PairingError.codeRejected(computer: link.computerName)
            }
            guard response.statusCode == 200 else {
                failure = .badAnswer(computer: link.computerName, status: response.statusCode)
                continue
            }
            guard let answer = JSON(data: data), answer.isObject else {
                throw PairingError.malformedAnswer(computer: link.computerName)
            }

            // The token belongs to the certificate the user confirmed; a different fingerprint (or none) means
            // this answer is not from that computer, so it is discarded.
            let fingerprint = (answer["fingerprint"].string ?? "").lowercased()
            guard fingerprint == link.fingerprint.lowercased() else {
                if fingerprint.isEmpty { throw PairingError.malformedAnswer(computer: link.computerName) }
                throw PairingError.wrongCertificate(computer: link.computerName)
            }
            guard let token = answer["token"].string, !token.isEmpty else {
                throw PairingError.malformedAnswer(computer: link.computerName)
            }
            let port = answer["port"].int ?? link.port
            guard (1...65535).contains(port) else {
                throw PairingError.malformedAnswer(computer: link.computerName)
            }
            let reportedHosts = answer["hosts"].array.compactMap(\.string).filter(PairLink.isLocalAddress)

            return PairedMac(
                name: link.computerName,
                hosts: reportedHosts.isEmpty ? link.hosts : reportedHosts,
                port: port,
                token: token,
                fingerprint: fingerprint
            )
        }

        throw failure
    }
}

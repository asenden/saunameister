import Foundation

/// Parsed `saunabridge://pair?host=<domain>&code=<CODE>` link (from the bridge QR code).
public struct PairingLink: Equatable, Sendable {
    public let host: String
    public let code: String

    public init(host: String, code: String) {
        self.host = host
        self.code = code
    }

    /// `https://<host>/api/v1`
    public var baseURL: URL {
        // host is pinned by `parse`; fall back to the configured bridge for hand-built links.
        URL(string: "https://\(host)/api/v1") ?? SaunaConfig.apiBase
    }

    public static func parse(_ url: URL) -> PairingLink? {
        guard url.scheme?.lowercased() == "saunabridge",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host?.lowercased() == "pair"
        else { return nil }

        func value(_ name: String) -> String? {
            components.queryItems?.first(where: { $0.name == name })?.value
        }

        // The bridge host is pinned to the passkey relying party: a link can never redirect pairing
        // (and with it the PIN and Face ID assertions) to another server.
        guard let rawHost = value("host"), isPlausibleHostname(rawHost),
              rawHost.lowercased() == SaunaConfig.relyingParty,
              let rawCode = value("code")
        else { return nil }

        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !code.isEmpty else { return nil }
        return PairingLink(host: rawHost.lowercased(), code: code)
    }

    /// Letters, digits, `-` and `.` only; non-empty labels that do not start or end with `-`.
    private static func isPlausibleHostname(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253 else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        return labels.allSatisfy { label in
            !label.isEmpty && label.count <= 63
                && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}

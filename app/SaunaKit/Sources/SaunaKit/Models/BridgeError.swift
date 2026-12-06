import Foundation

/// Error body of the bridge: `{"error": code, "detail": German text, ...extras}`.
public struct BridgeError: Error, Codable, Sendable, Equatable {
    public var code: String
    public var detail: String
    public var remainingAttempts: Int?
    public var until: Date?

    public init(code: String, detail: String, remainingAttempts: Int? = nil, until: Date? = nil) {
        self.code = code
        self.detail = detail
        self.remainingAttempts = remainingAttempts
        self.until = until
    }

    enum CodingKeys: String, CodingKey {
        case code = "error"
        case detail
        case remainingAttempts = "remaining_attempts"
        case until
    }
}

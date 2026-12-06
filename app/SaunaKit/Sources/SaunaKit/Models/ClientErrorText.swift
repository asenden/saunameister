import Foundation

/// What a secondary model shows for a failed bridge call (same texts as `SaunaModel`).
enum ClientFailure {
    case unauthorized
    case message(String)
    case ignored

    init(_ failure: any Error) {
        if failure is CancellationError { self = .ignored; return }
        switch failure as? ClientError {
        case .unauthorized: self = .unauthorized
        case .bridge(let e): self = .message(e.detail)
        case .unreachable: self = .message("Dienst nicht erreichbar")   // never the raw transport text
        case .decoding, nil: self = .message("Unerwartete Antwort vom Dienst")
        }
    }
}

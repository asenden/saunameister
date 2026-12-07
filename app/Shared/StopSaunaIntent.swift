import AppIntents
import SaunaKit
import WidgetKit

/// "Stoppen" in the Live Activity. Stops right away: no confirmation, no PIN, nothing but the
/// device token. Runs in the app's process (LiveActivityIntent), also while the device is locked.
struct StopSaunaIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Sauna stoppen"

    func perform() async throws -> some IntentResult {
        guard let client = BridgeSession.pairedClient() else { throw StopSaunaError.notPaired }
        let status: StatusDTO?
        do {
            // An unreadable answer to a stop that went through is still a stop (nil): no error shown.
            status = try await client.stopIgnoringUnreadableReply()
        } catch {
            throw StopSaunaError(error)
        }
        // The bridge ends the Live Activity by push; the widgets show "Aus" right away
        // (without a readable answer they fetch the status themselves).
        if let status { AppGroupSnapshotStore().save(status, at: .now) }
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

/// German text for a failed stop (bridge errors are shown as they come).
struct StopSaunaError: Error, CustomLocalizedStringResourceConvertible {
    let message: String

    static let notPaired = StopSaunaError(message: "Nicht gekoppelt – bitte die Sauna-App öffnen.")

    init(message: String) {
        self.message = message
    }

    init(_ error: any Error) {
        message = switch error as? ClientError {
        case .unauthorized: "Gerät nicht mehr gekoppelt – bitte die Sauna-App öffnen."
        case .bridge(let e): e.detail
        case .unreachable: "Dienst nicht erreichbar"
        case .decoding, nil: "Unerwartete Antwort vom Dienst"
        }
    }

    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

import Foundation
import Observation

/// Logic of the "Verlauf" tab.
@MainActor @Observable
public final class HistoryModel {
    /// Newest first, as delivered by the bridge.
    public private(set) var sessions: [SessionSummary] = []
    public private(set) var error: String?
    public private(set) var isLoading = false
    public private(set) var needsPairing = false

    @ObservationIgnored private let api: any BridgeAPI

    public init(api: any BridgeAPI) {
        self.api = api
    }

    public func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            sessions = try await api.sessions()
            error = nil
        } catch {
            handle(error)
        }
    }

    /// nil (and `error` set) when the session cannot be loaded.
    public func detail(id: Int) async -> SessionDetail? {
        do {
            let detail = try await api.session(id: id)
            error = nil
            return detail
        } catch {
            handle(error)
            return nil
        }
    }

    private func handle(_ failure: any Error) {
        switch ClientFailure(failure) {
        case .unauthorized: needsPairing = true
        case .message(let text): error = text
        case .ignored: break
        }
    }
}

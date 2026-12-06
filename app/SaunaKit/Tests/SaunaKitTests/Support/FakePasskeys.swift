import Foundation
import Synchronization
@testable import SaunaKit

/// `PasskeyAuthorizing` test double: every ceremony answers `result` and is recorded with its options.
final class FakePasskeys: PasskeyAuthorizing {
    private struct State {
        var result: Result<String, PasskeyError>
        var assertions: [AssertionOptions] = []
        var registrations: [RegistrationOptions] = []
    }
    private let state: Mutex<State>

    init(result: Result<String, PasskeyError> = .success(#"{"id":"credential"}"#)) {
        state = Mutex(State(result: result))
    }

    var assertions: [AssertionOptions] { state.withLock { $0.assertions } }
    var registrations: [RegistrationOptions] { state.withLock { $0.registrations } }

    func assert(_ o: AssertionOptions) async throws -> String {
        try state.withLock { s in
            s.assertions.append(o)
            return try s.result.get()
        }
    }

    func register(_ o: RegistrationOptions) async throws -> String {
        try state.withLock { s in
            s.registrations.append(o)
            return try s.result.get()
        }
    }
}

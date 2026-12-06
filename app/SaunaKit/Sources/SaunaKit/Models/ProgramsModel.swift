import Foundation
import Observation

/// Logic of the "Programme" tab.
@MainActor @Observable
public final class ProgramsModel {
    public private(set) var programs: [Program] = []
    public private(set) var error: String?
    public private(set) var isLoading = false
    public private(set) var needsPairing = false

    @ObservationIgnored private let api: any BridgeAPI

    public init(api: any BridgeAPI) {
        self.api = api
    }

    /// Sauna, Sanarium, Infrarot; within a mode the bridge's order.
    public var grouped: [(Mode, [Program])] {
        [Mode.sauna, .sanarium, .infrared].map { mode in (mode, programs.filter { $0.mode == mode }) }
    }

    public func load() async {
        await run { self.programs = try await $0.programs() }
    }

    /// The bridge starts nothing; the answer is the new status, which the caller hands to `SaunaModel`.
    public func select(_ program: Program) async -> StatusDTO? {
        var result: StatusDTO?
        await run { result = try await $0.selectProgram(id: program.id) }
        return result
    }

    public func add(name: String) async {
        guard let name = validated(name) else { return }
        await run { self.programs = try await $0.addProgram(name: name) }
    }

    public func rename(_ program: Program, to name: String) async {
        guard let name = validated(name) else { return }
        await run { self.programs = try await $0.renameProgram(id: program.id, name: name) }
    }

    public func delete(_ program: Program) async {
        await run { self.programs = try await $0.deleteProgram(id: program.id) }
    }

    private func validated(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            error = "Name darf nicht leer sein."
            return nil
        }
        return trimmed
    }

    private func run(_ work: (any BridgeAPI) async throws -> Void) async {
        isLoading = true
        defer { isLoading = false }
        do {
            try await work(api)
            error = nil
        } catch {
            switch ClientFailure(error) {
            case .unauthorized: needsPairing = true
            case .message(let text): self.error = text
            case .ignored: break
            }
        }
    }
}

import Foundation
import Synchronization
@testable import SaunaKit

/// Records requests and answers with a configurable status/body.
final class StubTransport: HTTPTransport, Sendable {
    private struct State {
        var requests: [URLRequest] = []
        var status: Int
        var body: Data
        var error: URLError?
    }
    private let state: Mutex<State>

    init(status: Int = 200, body: Data = Data()) {
        state = Mutex(State(status: status, body: body))
    }
    convenience init(status: Int = 200, body: String) { self.init(status: status, body: Data(body.utf8)) }
    convenience init(status: Int = 200, json: String) { self.init(status: status, body: Data(json.utf8)) }
    convenience init(status: Int = 200, json: Data) { self.init(status: status, body: json) }
    convenience init(error: URLError) { self.init(); state.withLock { $0.error = error } }

    func respond(status: Int, body: Data) { state.withLock { $0.status = status; $0.body = body } }
    func respond(status: Int, body: String) { respond(status: status, body: Data(body.utf8)) }

    var requests: [URLRequest] { state.withLock { $0.requests } }
    var last: URLRequest { requests.last! }

    /// The last request body decoded as a JSON object.
    var lastJSON: [String: AnyHashable]? {
        guard let body = last.httpBody,
              let obj = try? JSONSerialization.jsonObject(with: body) as? [String: AnyHashable] else { return nil }
        return obj
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (status, body, error) = state.withLock { s -> (Int, Data, URLError?) in
            s.requests.append(request)
            return (s.status, s.body, s.error)
        }
        if let error { throw error }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (body, response)
    }
}

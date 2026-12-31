import Foundation
import Network

/// A small HTTP server on this machine, for tests that need the real behavior of `URLSession`.
final class LocalServer {
    struct Request {
        let method: String
        /// Includes the query.
        let path: String
        let body: String
    }

    struct Response {
        var status = 200
        var headers = [String: String]()
        var body = Data()
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.transloadit.tests.server")
    private let respond: (Request) -> Response
    private var received = [Request]()

    var requests: [Request] { queue.sync { received } }

    init(respond: @escaping (Request) -> Response) throws {
        self.respond = respond
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.read(connection, Data())
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success else { throw URLError(.cannotConnectToHost) }
    }

    func url(host: String = "localhost", _ path: String = "") -> URL {
        URL(string: "http://\(host):\(listener.port!.rawValue)\(path)")!
    }

    func stop() {
        listener.cancel()
    }

    private func read(_ connection: NWConnection, _ data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] chunk, _, isComplete, error in
            guard let self else { return }
            let data = data + (chunk ?? Data())
            if let request = Self.parse(data) {
                self.received.append(request)
                self.send(self.respond(request), on: connection)
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                self.read(connection, data)
            }
        }
    }

    /// Returns nil until the whole request has arrived.
    private static func parse(_ data: Data) -> Request? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let length = lines.lazy
            .map { $0.lowercased() }
            .first { $0.hasPrefix("content-length:") }
            .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
        let body = data[end.upperBound...]
        guard body.count >= length else { return nil }
        let start = lines[0].components(separatedBy: " ")
        return Request(method: start[0], path: start[1], body: String(decoding: body, as: UTF8.self))
    }

    private func send(_ response: Response, on connection: NWConnection) {
        var headers = response.headers
        headers["Content-Length"] = String(response.body.count)
        headers["Connection"] = "close"
        let head = "HTTP/1.1 \(response.status) Test\r\n" + headers.map { "\($0): \($1)\r\n" }.joined() + "\r\n"
        connection.send(content: Data(head.utf8) + response.body, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}

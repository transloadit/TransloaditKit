import Foundation
import TransloaditKit // Not testable: the samples must use the public API.
import XCTest

/// Compares the requests of every public method with the public OpenAPI document.
/// Run it with `Tests/APICoverage/run.sh`, which provides the document and the list of public methods.
final class APICoverageTests: XCTestCase {
    private typealias Sample = (_ client: Transloadit, _ file: URL) async throws -> Void

    private static let steps = [Step(name: "resize", robot: "/image/resize", options: ["width": 50])]

    /// One call for each public method that sends requests.
    private static let samples: [String: Sample] = [
        "Transloadit.cancelAssembly(_:completion:)": { client, _ in
            let assembly = try await client.createAssembly(steps: steps)
            RecordingURLProtocol.clear()
            _ = try await value { client.cancelAssembly(assembly, completion: $0) }
        },
        "Transloadit.createAssembly(steps:andUpload:customFields:)": { client, file in
            _ = try await client.createAssembly(steps: steps, andUpload: [file])
            try await finishUploads(client)
        },
        "Transloadit.createAssembly(steps:andUpload:customFields:completion:)": { client, file in
            _ = try await value { client.createAssembly(steps: steps, andUpload: [file], completion: $0) }
            try await finishUploads(client)
        },
        "Transloadit.createAssembly(steps:expectedNumberOfFiles:customFields:)": { client, _ in
            _ = try await client.createAssembly(steps: steps, expectedNumberOfFiles: 0)
        },
        "Transloadit.createAssembly(steps:expectedNumberOfFiles:customFields:completion:)": { client, _ in
            _ = try await value { client.createAssembly(steps: steps, expectedNumberOfFiles: 0, completion: $0) }
        },
        "Transloadit.createAssembly(templateId:andUpload:customFields:completion:)": { client, file in
            _ = try await value { client.createAssembly(templateId: "template", andUpload: [file], completion: $0) }
            try await finishUploads(client)
        },
        "Transloadit.createAssembly(templateId:expectedNumberOfFiles:customFields:completion:)": { client, _ in
            _ = try await value {
                client.createAssembly(templateId: "template", expectedNumberOfFiles: 0, completion: $0)
            }
        },
        "Transloadit.fetchStatus(assemblyURL:completion:)": { client, _ in
            _ = try await value { client.fetchStatus(assemblyURL: RecordingURLProtocol.assemblyURL, completion: $0) }
        },
        "Transloadit.start()": { client, file in
            // Interrupt an upload, so that there is one to continue.
            RecordingURLProtocol.holdUploads(true)
            _ = try await client.createAssembly(steps: steps, andUpload: [file])
            try await waitUntil { RecordingURLProtocol.requests.contains { $0.method == "PATCH" } }
            client.stopRunningUploads()
            RecordingURLProtocol.holdUploads(false)
            RecordingURLProtocol.clear()
            // TUSKit cancels asynchronously, so continue with a new client that uses the same storage.
            let resumed = makeClient(file.deletingLastPathComponent())
            resumed.start()
            try await waitUntil { RecordingURLProtocol.requests.contains { $0.method == "PATCH" } }
            try await finishUploads(resumed)
        },
        "TransloaditPoller.pollAssemblyStatus(completion:)": { client, file in
            let (_, poller) = try await client.createAssembly(steps: steps, andUpload: [file])
            try await finishUploads(client)
            RecordingURLProtocol.clear()
            _ = try await value { poller.pollAssemblyStatus(completion: $0) }
        },
        "TransloaditPoller.waitForProcessing()": { client, file in
            let (_, poller) = try await client.createAssembly(steps: steps, andUpload: [file])
            try await finishUploads(client)
            RecordingURLProtocol.clear()
            try await poller.waitForProcessing()
        },
    ]

    /// Public methods that send no request, with the reason.
    private static let sendsNoRequest = [
        "AssemblyStatus.encode(to:)": "encodes a value",
        "Transloadit.didFinishUpload(id:url:context:client:)": "TUSKit callback, forwards to fileDelegate",
        "Transloadit.didStartUpload(id:context:client:)": "TUSKit callback, forwards to fileDelegate",
        "Transloadit.fileError(error:client:)": "TUSKit callback, forwards to fileDelegate",
        "Transloadit.progressFor(id:context:bytesUploaded:totalBytes:client:)":
            "TUSKit callback, forwards to fileDelegate",
        "Transloadit.reset()": "cancels uploads and clears the local cache",
        "Transloadit.stopRunningUploads()": "cancels uploads locally",
        "Transloadit.totalProgress(bytesUploaded:totalBytes:client:)": "TUSKit callback, forwards to fileDelegate",
        "Transloadit.uploadFailed(id:error:context:client:)": "TUSKit callback, forwards to fileDelegate",
    ]

    func testCoverageMatchesBaseline() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let documentPath = environment["TRANSLOADIT_OPENAPI"],
              let symbolsPath = environment["API_COVERAGE_SYMBOLS"] else {
            throw XCTSkip("Run Tests/APICoverage/run.sh to check the API coverage")
        }

        let methods = try Self.publicMethods(symbolsPath)
        let listed = Set(Self.samples.keys).union(Self.sendsNoRequest.keys)
        let problems = methods.subtracting(listed).sorted().map { "\($0) needs an entry in samples or sendsNoRequest" }
            + listed.subtracting(methods).sorted().map { "\($0) is not a public method, remove its entry" }
        guard problems.isEmpty else { throw CheckError(problems.joined(separator: "\n")) }

        let operations = try Self.operations(documentPath)
        var missing = Set(operations.filter { !$0.isResumable }.map(\.id))
        let total = missing.count
        var actual = Set<String>()
        for (method, sample) in Self.samples.sorted(by: { $0.key < $1.key }) {
            for request in try await Self.record(method, sample) {
                if let operation = Self.match(request, operations) {
                    missing.remove(operation.id)
                    actual.insert("\(operation.isResumable ? "resumable" : "supported") \(operation.id): \(method)")
                } else {
                    actual.insert("outside-document \(request.method) \(request.path): \(method)")
                }
            }
        }
        actual.formUnion(missing.map { "missing \($0)" })

        let report = actual.sorted().joined(separator: "\n") + "\n"
        print("Supported: \(total - missing.count) of \(total) API operations, missing: \(missing.count)")
        print("The TUSKit library sends the resumable requests, they are not counted above")
        print(report)

        let baselineURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("APICoverage/baseline.txt")
        if environment["API_COVERAGE_UPDATE"] != nil {
            return try Data(report.utf8).write(to: baselineURL)
        }
        let baseline = Set(try String(contentsOf: baselineURL, encoding: .utf8)
            .split(whereSeparator: \.isNewline).map(String.init))
        actual.subtracting(baseline).sorted().forEach { XCTFail("Add this line to the baseline: \($0)") }
        baseline.subtracting(actual).sorted().forEach { XCTFail("Remove this line from the baseline: \($0)") }
    }

    private struct CheckError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    // MARK: - Public methods and operations

    /// Reads all public methods and functions from the compiler's symbol graph.
    private static func publicMethods(_ path: String) throws -> Set<String> {
        struct Graph: Decodable {
            struct Symbol: Decodable {
                struct Kind: Decodable { let identifier: String }
                let kind: Kind
                let pathComponents: [String]
            }
            let symbols: [Symbol]
        }
        let symbols = try JSONDecoder().decode(Graph.self, from: Data(contentsOf: URL(fileURLWithPath: path))).symbols
        // Apps implement protocol requirements, the SDK only calls them.
        let protocols = Set(symbols.filter { $0.kind.identifier == "swift.protocol" }.map(\.pathComponents))
        var methods = Set<String>()
        let kinds = ["swift.method", "swift.type.method", "swift.func"]
        for symbol in symbols where kinds.contains(symbol.kind.identifier) {
            if protocols.contains(Array(symbol.pathComponents.dropLast())) { continue }
            let name = symbol.pathComponents.joined(separator: ".")
            // Overloads that differ only in types share a name; number them so that none is hidden.
            var unique = name, number = 1
            while !methods.insert(unique).inserted {
                number += 1
                unique = "\(name) #\(number)"
            }
        }
        return methods
    }

    private struct Operation {
        let id: String
        let method: String
        let segments: [String]
        var isResumable: Bool { segments.starts(with: ["resumable", "files"]) }
        var parameterCount: Int { segments.filter { $0.hasPrefix("{") }.count }
    }

    private static func operations(_ path: String) throws -> [Operation] {
        let document = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path)))
        let paths = try XCTUnwrap((document as? [String: Any])?["paths"] as? [String: [String: Any]])
        let operations = try paths.flatMap { path, item -> [Operation] in
            let segments = segments(path)
            // A parameter must be a whole segment: "{id}", not "{id}.json".
            let isSupported = segments.allSatisfy {
                !$0.contains("{") || $0.hasPrefix("{") && $0.firstIndex(of: "}") == $0.index(before: $0.endIndex)
            }
            guard item["$ref"] == nil, isSupported else {
                throw CheckError("This check does not support the $ref or partial path parameter of \(path)")
            }
            return item.compactMap { method, operation in
                guard let operation = operation as? [String: Any] else { return nil }
                let method = method.uppercased()
                let id = operation["operationId"] as? String ?? "\(method) \(path)"
                return Operation(id: id, method: method, segments: segments)
            }
        }
        guard !operations.isEmpty else { throw CheckError("The document has no operations") }
        return operations
    }

    private static func segments(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }

    /// A literal path has fewer parameters, so it wins over a template.
    private static func match(_ request: RecordingURLProtocol.Request, _ operations: [Operation]) -> Operation? {
        let path = segments(request.path)
        return operations.filter { operation in
            operation.method == request.method && operation.segments.count == path.count
                && zip(operation.segments, path).allSatisfy { $0.hasPrefix("{") || $0 == $1 }
        }.min { $0.parameterCount < $1.parameterCount }
    }

    // MARK: - Recording

    private static func record(
        _ method: String, _ sample: @escaping Sample
    ) async throws -> [RecordingURLProtocol.Request] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("sample.txt")
        try RecordingURLProtocol.fileContents.write(to: file)

        RecordingURLProtocol.clear()
        let client = makeClient(directory)
        let call = Task { try await sample(client, file) }
        let finished = XCTestExpectation(description: method)
        Task {
            _ = await call.result
            finished.fulfill()
        }
        guard await XCTWaiter.fulfillment(of: [finished], timeout: 10) == .completed else {
            throw CheckError("The sample call for \(method) timed out")
        }
        do {
            try await call.value
        } catch {
            throw CheckError("The sample call for \(method) failed: \(error)")
        }
        let requests = RecordingURLProtocol.requests
        guard !requests.isEmpty else { throw CheckError("\(method) sent no request") }
        return requests
    }

    private static func makeClient(_ directory: URL) -> Transloadit {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecordingURLProtocol.self]
        return Transloadit(
            credentials: .init(key: "fake-key", secret: "fake-secret"),
            sessionConfiguration: configuration,
            storageDir: directory.appendingPathComponent("tus")
        )
    }

    private static func value<T>(
        _ call: (@escaping (Result<T, TransloaditError>) -> Void) -> Void
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            call { continuation.resume(with: $0) }
        }
    }

    private static func finishUploads(_ client: Transloadit) async throws {
        try await waitUntil { client.remainingUploads == 0 }
    }

    private static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw URLError(.timedOut)
    }
}

/// Records each request and answers like the API would, without using the network.
private final class RecordingURLProtocol: URLProtocol {
    typealias Request = (method: String, path: String)

    static let fileContents = Data("Hello".utf8)
    static let assemblyURL = URL(string: "https://api2.transloadit.com/assemblies/0123456789abcdef0123456789abcdef")!
    private static let lock = NSLock()
    private static var recorded = [Request]()
    private static var holdsUploads = false

    static var requests: [Request] { locked { recorded } }
    static func clear() { locked { recorded = [] } }
    static func holdUploads(_ hold: Bool) { locked { holdsUploads = hold } }

    private static func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let method = request.httpMethod else { return }
        let hold = Self.locked { () -> Bool in
            // Keep the whole URL of another host, so that it never matches the document.
            Self.recorded.append((method, url.host == "api2.transloadit.com" ? url.path : url.absoluteString))
            return Self.holdsUploads && method == "PATCH"
        }
        if hold { return }

        let size = String(Self.fileContents.count)
        let headers = [
            "Location": "https://api2.transloadit.com/resumable/files/sample",
            "Upload-Length": size,
            "Upload-Offset": method == "HEAD" ? "0" : size,
        ]
        let body = """
        {"ok": "ASSEMBLY_COMPLETED", "message": "", "assembly_id": "\(Self.assemblyURL.lastPathComponent)",
        "assembly_ssl_url": "\(Self.assemblyURL)", "tus_url": "https://api2.transloadit.com/resumable/files/"}
        """
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

import XCTest
@testable import TransloaditKit

final class RequestBodyFileTests: XCTestCase {
    private var directory: URL!
    private var api: TransloaditAPI!

    override func setUpWithError() throws {
        try super.setUpWithError()
        ControlledURLProtocol.mode = .succeed
        ControlledURLProtocol.held = nil
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ControlledURLProtocol.self]
        api = TransloaditAPI(
            credentials: .init(key: "key", secret: "secret"),
            sessionConfiguration: configuration,
            signatureGenerator: { _, completion in completion(.success("signature")) }
        )
        api.bodyDirectory = directory
    }

    override func tearDownWithError() throws {
        api.session.invalidateAndCancel()
        try FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    func testRemovesTheBodyAfterSuccess() throws {
        wait(for: [createAssembly(.succeed)], timeout: 5)
        XCTAssertEqual(try files(), [])
    }

    func testRemovesTheBodyAfterAnError() throws {
        wait(for: [createAssembly(.fail, succeeds: false)], timeout: 5)
        XCTAssertEqual(try files(), [])
    }

    func testRemovesTheBodyAfterCancellation() throws {
        let finished = createAssembly(.hold, succeeds: false)
        waitUntil { ControlledURLProtocol.held != nil }
        XCTAssertEqual(try files().count, 1)

        api.session.getAllTasks { $0.forEach { $0.cancel() } }
        wait(for: [finished], timeout: 5)
        XCTAssertEqual(try files(), [])
    }

    func testRemovesTheBodyOfARequestFromAnEarlierRun() throws {
        let body = try makeFile("\(UUID().uuidString).uploadData", age: 60)
        let other = try makeFile("notes.txt", age: 60)
        for file in [body, other] {
            let task = api.session.uploadTask(with: URLRequest(url: URL(string: "https://example.com")!), fromFile: file)
            task.taskDescription = file.lastPathComponent
            // No callback is registered for these tasks, like after the app was started again.
            api.urlSession(api.session, task: task, didCompleteWithError: nil)
        }
        XCTAssertEqual(try files(), ["notes.txt"])
    }

    func testRemovesOnlyOldBodies() throws {
        let old = try makeFile("\(UUID().uuidString).uploadData", age: 90000)
        let kept = [
            try makeFile("\(UUID().uuidString).uploadData", age: 3600),
            try makeFile("\(UUID().uuidString).txt", age: 90000),
            try makeFile("notes.uploadData", age: 90000),
        ]

        wait(for: [createAssembly(.succeed)], timeout: 5)
        waitUntil { !FileManager.default.fileExists(atPath: old.path) }
        removeOldBodies()
        XCTAssertEqual(try files(), Set(kept.map(\.lastPathComponent)))
    }

    func testKeepsTheBodyOfARequestThatWaitsForMoreThanADay() throws {
        let waiting = createAssembly(.hold)
        waitUntil { ControlledURLProtocol.held != nil }
        let name = try XCTUnwrap(files().first)
        try setAge(172800, of: directory.appendingPathComponent(name))
        let old = try makeFile("\(UUID().uuidString).uploadData", age: 90000)

        // Another request cleans up, but must leave the waiting one alone.
        wait(for: [createAssembly(.succeed)], timeout: 5)
        waitUntil { !FileManager.default.fileExists(atPath: old.path) }
        removeOldBodies()
        XCTAssertEqual(try files(), [name])

        ControlledURLProtocol.held?.succeed()
        wait(for: [waiting], timeout: 5)
        XCTAssertEqual(try files(), [])
    }

    private func createAssembly(
        _ mode: ControlledURLProtocol.Mode,
        succeeds: Bool = true,
        line: UInt = #line
    ) -> XCTestExpectation {
        ControlledURLProtocol.mode = mode
        let finished = expectation(description: "request finished")
        api.createAssembly(templateId: "template", expectedNumberOfFiles: 0, customFields: [:]) { result in
            XCTAssertEqual((try? result.get()) != nil, succeeds, "\(result)", line: line)
            finished.fulfill()
        }
        return finished
    }

    /// Runs a cleanup and waits until it has checked every file.
    private func removeOldBodies() {
        let finished = expectation(description: "cleanup finished")
        api.removeOldBodyFiles { finished.fulfill() }
        wait(for: [finished], timeout: 5)
    }

    private func waitUntil(_ condition: @escaping () -> Bool) {
        let met = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        wait(for: [met], timeout: 5)
    }

    private func files() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
    }

    private func makeFile(_ name: String, age: TimeInterval) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data().write(to: url)
        try setAge(age, of: url)
        return url
    }

    private func setAge(_ age: TimeInterval, of url: URL) throws {
        let date = Date().addingTimeInterval(-age)
        try FileManager.default.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: url.path)
    }
}

/// Answers, fails or holds each request, depending on the mode when it starts.
private final class ControlledURLProtocol: URLProtocol {
    enum Mode { case succeed, fail, hold }

    private static let lock = NSLock()
    private static var _mode = Mode.succeed
    private static var _held: ControlledURLProtocol?

    static var mode: Mode {
        get { locked { _mode } }
        set { locked { _mode = newValue } }
    }

    static var held: ControlledURLProtocol? {
        get { locked { _held } }
        set { locked { _held = newValue } }
    }

    private static func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        switch Self.mode {
        case .succeed: succeed()
        case .fail: client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        case .hold: Self.held = self
        }
    }

    override func stopLoading() {
        if Self.held === self { Self.held = nil }
    }

    func succeed() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Fixtures.makeAssemblyResponse(assembly: Fixtures.makeAssembly()))
        client?.urlProtocolDidFinishLoading(self)
    }
}

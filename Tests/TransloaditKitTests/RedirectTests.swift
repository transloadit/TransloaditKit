import XCTest
@testable import TransloaditKit

final class RedirectTests: XCTestCase {
    private enum Call: CaseIterable {
        case create, fetchStatus, cancel
    }

    private var servers = [LocalServer]()

    override func tearDown() {
        servers.forEach { $0.stop() }
        servers = []
        super.tearDown()
    }

    func testDoesNotFollowRedirectsToAnotherHost() throws {
        for status in [301, 302, 303, 307, 308] {
            let other = try makeServer { _ in Self.answer }
            let first = try makeServer { _ in
                .init(status: status, headers: ["Location": other.url(host: "127.0.0.1", "/other").absoluteString])
            }
            for call in Call.allCases {
                XCTAssertFalse(succeeds(call, on: first, with: .ephemeral), "\(call) \(status)")
            }
            XCTAssertEqual(first.requests.map(\.method), ["POST", "GET", "DELETE"], "\(status)")
            XCTAssertEqual(other.requests.map(\.method), [], "\(status)")
        }
    }

    func testDoesNotFollowRedirectsWithTheConfigurationOfASession() throws {
        let other = try makeServer { _ in Self.answer }
        let first = try makeServer { _ in
            .init(status: 307, headers: ["Location": other.url(host: "127.0.0.1", "/other").absoluteString])
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        XCTAssertFalse(succeeds(.fetchStatus, on: first, with: .ephemeral, session: session))
        XCTAssertEqual(other.requests.count, 0)

        // The app's own requests are not affected.
        let finished = expectation(description: "request finished")
        session.dataTask(with: first.url("/own")) { data, _, _ in
            XCTAssertEqual(data, Self.answer.body)
            finished.fulfill()
        }.resume()
        wait(for: [finished], timeout: 10)
        XCTAssertEqual(other.requests.count, 1)
    }

    func testFollowsRedirectsOnTheSameHostOnlyForGet() throws {
        let server = try makeServer { request in
            request.path == "/moved" ? Self.answer : .init(status: 307, headers: ["Location": "/moved"])
        }
        XCTAssertTrue(succeeds(.fetchStatus, on: server, with: .ephemeral))
        XCTAssertEqual(server.requests.filter { $0.path == "/moved" }.map(\.method), ["GET"])
        XCTAssertFalse(succeeds(.create, on: server, with: .ephemeral))
        XCTAssertFalse(succeeds(.cancel, on: server, with: .ephemeral))
        XCTAssertEqual(server.requests.filter { $0.path == "/moved" }.count, 1)
    }

    #if os(macOS)
    // Package tests have no app that a simulator could run in the background.
    func testIgnoresAnswersFromAnotherHostInBackgroundSessions() throws {
        let other = try makeServer { _ in Self.answer }
        let first = try makeServer { request in
            request.path == "/direct"
                ? Self.answer
                : .init(status: 302, headers: ["Location": other.url(host: "127.0.0.1", "/other").absoluteString])
        }
        for call in Call.allCases {
            let configuration = URLSessionConfiguration.background(withIdentifier: UUID().uuidString)
            XCTAssertFalse(succeeds(call, on: first, with: configuration), "\(call)")
        }
        let configurationForReason = URLSessionConfiguration.background(withIdentifier: UUID().uuidString)
        assertUnexpectedRedirect(error(of: .create, on: first, with: configurationForReason))
        // This is why the answer has to be checked.
        XCTAssertEqual(other.requests.count, 4)

        let configuration = URLSessionConfiguration.background(withIdentifier: UUID().uuidString)
        XCTAssertTrue(succeeds(.fetchStatus, on: first, path: "/direct", with: configuration))
    }

    func testIgnoresAnswersToAnotherMethodInBackgroundSessions() throws {
        // The system turns the request into a GET request.
        let server = try makeServer { request in
            request.path == "/moved" ? Self.answer : .init(status: 303, headers: ["Location": "/moved"])
        }
        for call in [Call.create, .cancel] {
            let configuration = URLSessionConfiguration.background(withIdentifier: UUID().uuidString)
            XCTAssertFalse(succeeds(call, on: server, with: configuration), "\(call)")
        }
        XCTAssertEqual(server.requests.map(\.method), ["POST", "GET", "DELETE", "GET"])
    }
    #endif

    func testComparesEachRedirectWithTheOneBefore() throws {
        let api = TransloaditAPI(
            credentials: .init(key: "key", secret: nil),
            sessionConfiguration: .ephemeral,
            signatureGenerator: { _, completion in completion(.success("signature")) }
        )
        defer { api.session.invalidateAndCancel() }
        let task = api.session.dataTask(with: URL(string: "http://a.example")!)
        func follows(_ from: String, _ to: String) throws -> Bool {
            let response = try XCTUnwrap(
                HTTPURLResponse(url: URL(string: from)!, statusCode: 302, httpVersion: nil, headerFields: nil)
            )
            var request: URLRequest?
            api.urlSession(
                api.session, task: task, willPerformHTTPRedirection: response,
                newRequest: URLRequest(url: URL(string: to)!), completionHandler: { request = $0 }
            )
            return request != nil
        }
        XCTAssertTrue(try follows("http://a.example", "https://a.example"))
        XCTAssertFalse(try follows("https://a.example", "http://a.example"))
    }

    /// Answers like the API: with a redirect to the redirect_url of the Template, unless the query turns it off.
    func testCreatesAnAssemblyIfTheTemplateContainsARedirectURL() throws {
        let page = try makeServer { _ in .init(body: Data("<html></html>".utf8)) }
        let server = try makeServer { request in
            if request.path == "/assemblies?redirect=false" { return Self.answer }
            return .init(status: 302, headers: ["Location": page.url(host: "127.0.0.1", "/page").absoluteString])
        }
        XCTAssertTrue(succeeds(.create, on: server, with: .ephemeral))
        XCTAssertEqual(server.requests.map(\.method), ["POST"])
        XCTAssertEqual(page.requests.count, 0)
    }

    func testAnswersWithoutAnAssemblyAreErrors() throws {
        for body in ["", "{}", "null", "[]", "<html></html>", #"{"ok": "ASSEMBLY_COMPLETED"}"#] {
            let server = try makeServer { _ in .init(body: Data(body.utf8)) }
            for call in Call.allCases {
                XCTAssertFalse(succeeds(call, on: server, with: .ephemeral), "\(call) \(body)")
            }
        }
    }

    func testComparesHosts() {
        func isSame(_ from: String, _ to: String) -> Bool {
            TransloaditAPI.isSameHost(URL(string: from), URL(string: to))
        }
        XCTAssertTrue(isSame("https://a.example/1", "https://A.example:443/2"))
        XCTAssertTrue(isSame("http://a.example", "https://a.example"))
        XCTAssertFalse(isSame("https://a.example", "http://a.example"))
        XCTAssertFalse(isSame("https://a.example", "https://a.example:8443"))
        XCTAssertFalse(isSame("http://a.example", "https://a.example:8443"))
        XCTAssertFalse(isSame("https://a.example", "https://b.a.example"))
        XCTAssertFalse(isSame("https://a.example", "https://a.example.org"))
        XCTAssertFalse(TransloaditAPI.isSameHost(nil, nil))
    }

    /// Can be read as an Assembly and as its status.
    private static let answer = LocalServer.Response(body: Data("""
        {"ok": "ASSEMBLY_COMPLETED", "message": "Done", "assembly_id": "1", "tus_url": "https://example.com/tus", \
        "assembly_ssl_url": "https://example.com/1"}
        """.utf8))

    private func makeServer(respond: @escaping (LocalServer.Request) -> LocalServer.Response) throws -> LocalServer {
        let server = try LocalServer(respond: respond)
        servers.append(server)
        return server
    }

    private func succeeds(
        _ call: Call,
        on server: LocalServer,
        path: String = "/status",
        with configuration: URLSessionConfiguration,
        session: URLSession? = nil
    ) -> Bool {
        error(of: call, on: server, path: path, with: configuration, session: session) == nil
    }

    private func assertUnexpectedRedirect(_ error: Error?, line: UInt = #line) {
        guard case .couldNotCreateAssembly(TransloaditAPIError.unexpectedRedirect)? = error as? TransloaditAPIError else {
            return XCTFail("\(String(describing: error))", line: line)
        }
    }

    private func error(
        of call: Call,
        on server: LocalServer,
        path: String = "/status",
        with configuration: URLSessionConfiguration,
        session: URLSession? = nil
    ) -> Error? {
        let signatureGenerator: SignatureGenerator = { _, completion in completion(.success("signature")) }
        let credentials = Transloadit.Credentials(key: "key", secret: nil)
        let api = session.map {
            TransloaditAPI(credentials: credentials, session: $0, signatureGenerator: signatureGenerator)
        } ?? TransloaditAPI(
            credentials: credentials, sessionConfiguration: configuration, signatureGenerator: signatureGenerator
        )
        api.basePath = server.url()
        defer { api.session.invalidateAndCancel() }

        let finished = expectation(description: "\(call) finished")
        var received: Error?
        func finish<T>(_ result: Result<T, TransloaditAPIError>) {
            if case .failure(let error) = result { received = error }
            finished.fulfill()
        }
        let url = server.url(path)
        switch call {
        case .create:
            api.createAssembly(templateId: "template", expectedNumberOfFiles: 0, customFields: [:], completion: finish)
        case .fetchStatus:
            api.fetchStatus(assemblyURL: url, completion: finish)
        case .cancel:
            api.cancelAssembly(Assembly(id: "1", error: nil, tusURL: url, url: url), completion: finish)
        }
        wait(for: [finished], timeout: 10)
        return received
    }
}

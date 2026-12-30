import Foundation
import XCTest
@testable import TransloaditKit

final class TransloaditPollerTests: XCTestCase {
    private var transloadit: Transloadit!

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        transloadit = Transloadit(
            credentials: .init(key: "I am a key", secret: "I am a secret"),
            sessionConfiguration: configuration
        )
    }

    override func tearDown() {
        transloadit = nil
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testWaitForProcessingReturnsWhenCompleted() {
        XCTAssertNil(waitForProcessing(endingWith: .completed))
    }

    func testWaitForProcessingThrowsWhenCanceled() {
        assertNotCompleted(waitForProcessing(endingWith: .canceled), status: .canceled)
    }

    func testWaitForProcessingThrowsWhenAborted() {
        assertNotCompleted(waitForProcessing(endingWith: .aborted), status: .aborted)
    }

    func testPollingAgainFromTheCallbackAddsNoExtraCalls() {
        let assembly = Fixtures.makeAssembly()
        Network.prepareNetworkForStatusCheck(assemblyURL: assembly.url)
        let poller = TransloaditPoller(transloadit: transloadit, didFinish: { _ in })
        poller.assemblyURL = assembly.url

        let finished = expectation(description: "Waiting for processing to end")
        var statuses = [AssemblyStatus.ProcessingStatus?]()
        func poll() {
            poller.pollAssemblyStatus { result in
                let status = (try? result.get())?.processingStatus
                statuses.append(status)
                if status == .uploading { poll() } else { finished.fulfill() }
            }
        }
        poll()

        wait(for: [finished], timeout: 5)
        XCTAssertEqual(statuses, [.uploading, .completed])
    }

    func testWaitForProcessingThrowsWhenTheClientIsReleased() {
        let assembly = Fixtures.makeAssembly()
        Network.prepareNetworkForStatusCheck(assemblyURL: assembly.url)
        let poller = TransloaditPoller(transloadit: transloadit, didFinish: { _ in })
        poller.assemblyURL = assembly.url

        let failed = expectation(description: "Waiting for an error")
        poller.pollAssemblyStatus { result in
            if case .success = result { self.transloadit = nil }
        }
        Task {
            do { try await poller.waitForProcessing() } catch { failed.fulfill() }
        }
        wait(for: [failed], timeout: 5)
    }

    func testRetryingFromTheCallbackAfterTheClientIsReleasedDoesNotRecurse() {
        let poller = TransloaditPoller(transloadit: transloadit, didFinish: { _ in })
        transloadit = nil

        let finished = expectation(description: "Waiting for the last error")
        var depth = 0
        var maximumDepth = 0
        var attempts = 0
        func poll() {
            depth += 1
            maximumDepth = max(maximumDepth, depth)
            poller.pollAssemblyStatus { _ in
                attempts += 1
                if attempts < 10 { poll() } else { finished.fulfill() }
            }
            depth -= 1
        }
        poller.assemblyURL = Fixtures.makeAssembly().url
        poll()

        wait(for: [finished], timeout: 5)
        XCTAssertEqual(maximumDepth, 1)
    }

    func testFinishesWhenTheStatusCannotBeFetched() {
        let url = Fixtures.makeAssembly().url
        MockURLProtocol.prepareResponse(for: url, method: "GET") { _ in
            MockURLProtocol.Response(status: 200, headers: [:], data: Data("no JSON".utf8))
        }
        let finished = expectation(description: "Waiting for the end of polling")
        let poller = TransloaditPoller(transloadit: transloadit, didFinish: { _ in finished.fulfill() })
        poller.assemblyURL = url
        poller.pollAssemblyStatus { result in
            if case .success = result { XCTFail("Expected an error") }
        }

        wait(for: [finished], timeout: 5)
    }

    func testFinishedPollerKeepsNewerPollerForTheSameFiles() {
        let files = [URL(fileURLWithPath: "/tmp/file")]
        let pollers = TransloaditPollers()
        let old = TransloaditPoller(transloadit: transloadit, didFinish: { _ in })
        let new = TransloaditPoller(transloadit: transloadit, didFinish: { _ in })
        pollers.register(new, for: files)

        pollers.remove(old, for: files)
        XCTAssertTrue(pollers.get(for: files) === new)
        pollers.remove(new, for: files)
        XCTAssertNil(pollers.get(for: files))
    }

    /// Reports `.uploading` once, then `status`. Waits twice at the same time and once more afterwards.
    /// Returns the error that all three calls threw, if any.
    private func waitForProcessing(
        endingWith status: AssemblyStatus.ProcessingStatus,
        line: UInt = #line
    ) -> Error? {
        let assembly = Fixtures.makeAssembly()
        Network.prepareNetworkForStatusCheck(assemblyURL: assembly.url, expectedStatus: status)
        let poller = TransloaditPoller(transloadit: transloadit, didFinish: { _ in })
        poller.assemblyURL = assembly.url

        func wait() async -> Error? {
            do {
                try await poller.waitForProcessing()
                return nil
            } catch {
                return error
            }
        }

        let finished = expectation(description: "Waiting for processing to end")
        var errors = [Error?]()
        Task {
            async let first = wait()
            async let second = wait()
            errors = await [first, second]
            errors.append(await wait())
            finished.fulfill()
        }

        self.wait(for: [finished], timeout: 5)
        XCTAssertEqual(errors.count, 3, line: line)
        XCTAssertEqual(Set(errors.map { String(describing: $0) }).count, 1, "\(errors)", line: line)
        return errors.first ?? nil
    }

    private func assertNotCompleted(_ error: Error?, status: AssemblyStatus.ProcessingStatus, line: UInt = #line) {
        guard case .assemblyNotCompleted(let receivedStatus)? = error as? TransloaditPollerError else {
            XCTFail("Expected assemblyNotCompleted, got \(String(describing: error))", line: line)
            return
        }
        XCTAssertEqual(receivedStatus, status, line: line)
    }
}

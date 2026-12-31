import XCTest
import TransloaditKit

final class CredentialsTests: XCTestCase {
    func testPrintsNoSecret() {
        let credentials = Transloadit.Credentials(key: "my-key", secret: "my-secret")
        let client = Transloadit(credentials: credentials, sessionConfiguration: .ephemeral)
        var dumped = ""
        dump(credentials, to: &dumped)
        var dumpedClient = ""
        dump(client, to: &dumpedClient)

        for text in ["\(credentials)", String(reflecting: credentials), "\([credentials])", dumped, dumpedClient] {
            XCTAssertTrue(text.contains("my-key"), text)
            XCTAssertFalse(text.contains("my-secret"), text)
        }
        XCTAssertEqual("\(credentials)", #"Credentials(key: "my-key", secret: hidden)"#)
        XCTAssertEqual(
            "\(Transloadit.Credentials(key: "my-key", secret: nil))",
            #"Credentials(key: "my-key", secret: nil)"#
        )
    }
}

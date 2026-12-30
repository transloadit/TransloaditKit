import XCTest
@testable import TransloaditKit

final class HMACTests: XCTestCase {
    func testCoversAllBytesOfTextOutsideASCII() {
        XCTAssertEqual(
            #"{"fields":{"name":"Zoë 🎉"}}"#.hmac(key: "sécret"),
            "752a7b1cd48b23edad61e552a0d380a233da36973d71ae9786a954fb682f3cfe14bbd30b8ea7c583c90d8491a376d5a9"
        )
    }
}

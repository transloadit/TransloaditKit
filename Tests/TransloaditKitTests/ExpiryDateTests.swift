import Foundation
import XCTest
@testable import TransloaditKit

final class ExpiryDateTests: XCTestCase {
    func testUsesTheCalendarYearAroundNewYear() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))

        for year in 2026...2032 {
            for (month, day) in (26...31).map({ (12, $0) }) + (1...3).map({ (1, $0) }) {
                let date = try XCTUnwrap(
                    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
                )
                XCTAssertEqual(
                    TransloaditAPI.expiryFormatter.string(from: date),
                    String(format: "%04d/%02d/%02d 12:00:0+00:00", year, month, day)
                )
            }
        }
    }
}

import XCTest
@testable import WidgetSandbox

/// The bounds of the byte helpers under the parsers of widget output.
final class SpanBytesTests: XCTestCase {
    func testSearchesStayInside() {
        let hay = Array("abcabc".utf8), needle = Array("abc".utf8), long = Array("abcabcabc".utf8), empty: [UInt8] = []
        let span = hay.span
        XCTAssertEqual(span.index(of: UInt8(ascii: "c"), from: 3), 5)
        XCTAssertNil(span.index(of: UInt8(ascii: "a"), from: 6))
        XCTAssertNil(span.index(of: UInt8(ascii: "a"), from: -1))
        XCTAssertEqual(span.index(of: needle.span, from: 1), 3)
        XCTAssertNil(span.index(of: needle.span, from: 4))
        XCTAssertNil(span.index(of: long.span, from: 0))
        XCTAssertNil(span.index(of: empty.span, from: 0))
        XCTAssertTrue(span.matches(needle.span, at: 3))
        XCTAssertFalse(span.matches(needle.span, at: 4))
        XCTAssertFalse(span.matches(needle.span, at: -1))
        XCTAssertFalse(span.matches("abc", at: 4))
    }

    func testNumberOfUnterminatedBytes() {
        let digits = Array("12.5999".utf8)
        XCTAssertEqual(cNumber(digits.span.extracting(0..<4)), 12.5)
        XCTAssertEqual(cNumber(digits.span.extracting(0..<0)), 0)
    }
}

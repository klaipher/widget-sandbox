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

    /// Every length around the vector widths, with the one high byte at every place.
    func testIsASCII() {
        for count in 0..<70 {
            var bytes = [UInt8](repeating: 0x7f, count: count)
            XCTAssertTrue(bytes.span.isASCII)
            for k in 0..<count {
                bytes[k] = 0x80
                XCTAssertFalse(bytes.span.isASCII, "\(count) \(k)")
                bytes[k] = 0x7f
            }
        }
    }

    func testWordSetMatchesWholeWords() {
        let set = CanvasBatchFastPath.WordSet("arc arcTo rect")
        func has(_ s: String) -> Bool { let b = Array(s.utf8); return set.contains(b.span) }
        for word in ["arc", "arcTo", "rect"] { XCTAssertTrue(has(word), word) }
        for word in ["", "a", "arcT", "arcTO", "rec", "recto", "arcToo", "translate"] { XCTAssertFalse(has(word), word) }
    }

    /// The command kinds are compared as packed bytes: only the exact names pass.
    func testCanvasCommandKinds() {
        func passes(_ command: String) -> Bool { CanvasBatchFastPath.accept("[{\"op\":\"canvas\",\"id\":3,\"cmds\":[\(command)]}]") != nil }
        XCTAssertTrue(passes("[\"c\",\"lineTo\",[1,2]]"))
        XCTAssertTrue(passes("[\"r\",10,10]"))
        XCTAssertTrue(passes("[\"gs\",1,0.5,\"red\"]"))
        XCTAssertTrue(passes("[\"pn\",1,null]"))
        for kind in ["", "C", "\0c", "\0r", "\\u0000c", "cc", "rr", "sg", "ccc", "\u{e9}"] {
            XCTAssertFalse(passes("[\"\(kind)\",\"lineTo\",[1,2]]"), kind)
            XCTAssertFalse(passes("[\"\(kind)\",10,10]"), kind)
        }
    }

    func testNumberOfUnterminatedBytes() {
        let digits = Array("12.5999".utf8)
        XCTAssertEqual(cNumber(digits.span.extracting(0..<4)), 12.5)
        XCTAssertEqual(cNumber(digits.span.extracting(0..<0)), 0)
    }
}

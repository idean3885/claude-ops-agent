import CoreGraphics
import NookModules
import XCTest

final class WindowFitTests: XCTestCase {
    private let current = CGRect(x: 100, y: 300, width: 468, height: 428)
    private let chrome = CGSize(width: 0, height: 28)

    func test_내용이_커지면_위쪽_끝을_두고_아래로만_늘어난다() throws {
        let frame = try XCTUnwrap(WindowFit.topAnchored(current: current, chrome: chrome, content: CGSize(width: 468, height: 600)))
        XCTAssertEqual(frame.maxY, current.maxY)
        XCTAssertEqual(frame.minX, current.minX)
        XCTAssertEqual(frame.height, 628)
        XCTAssertLessThan(frame.minY, current.minY)
    }

    func test_내용이_작아지면_위쪽_끝을_두고_아래에서_줄어든다() throws {
        let frame = try XCTUnwrap(WindowFit.topAnchored(current: current, chrome: chrome, content: CGSize(width: 468, height: 200)))
        XCTAssertEqual(frame.maxY, current.maxY)
        XCTAssertEqual(frame.height, 228)
        XCTAssertGreaterThan(frame.minY, current.minY)
    }

    func test_새_프레임은_폭과_높이가_0보다_크다() throws {
        let frame = try XCTUnwrap(WindowFit.topAnchored(current: .zero, chrome: chrome, content: CGSize(width: 440, height: 300)))
        XCTAssertEqual(frame.width, 440)
        XCTAssertGreaterThan(frame.height, 0)
    }

    func test_내용_크기가_0이면_윈도우를_바꾸지_않는다() {
        XCTAssertNil(WindowFit.topAnchored(current: current, chrome: chrome, content: .zero))
        XCTAssertNil(WindowFit.topAnchored(current: current, chrome: chrome, content: CGSize(width: 0, height: 300)))
        XCTAssertNil(WindowFit.topAnchored(current: current, chrome: chrome, content: CGSize(width: 468, height: 0)))
    }

    func test_크기가_같으면_바꾸지_않는다() {
        XCTAssertNil(WindowFit.topAnchored(current: current, chrome: chrome, content: CGSize(width: 468, height: 400)))
    }
}

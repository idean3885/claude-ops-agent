import CoreGraphics
import XCTest
@testable import PasswordsCore

/// 말풍선 꼬리는 상단 바 아이콘 바로 아래에 닿고 아이콘 가운데를 가리켜야 어느 아이콘에서 열렸는지 보인다 (#1396).
final class BubbleLayoutTests: XCTestCase {
    private let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
    private let content = CGSize(width: 320, height: 300)

    func test_꼬리_끝이_아이콘_바로_아래에_닿고_가운데를_가리킨다() {
        let anchor = CGRect(x: 700, y: 875, width: 24, height: 24)
        let layout = BubbleLayout(anchor: anchor, content: content, visible: visible)
        XCTAssertEqual(layout.frame.maxY, anchor.minY)
        XCTAssertEqual(layout.frame.height, content.height + BubbleLayout.arrowHeight)
        XCTAssertEqual(layout.frame.minX + layout.arrowX, anchor.midX)
    }

    // 오른쪽 끝 아이콘이면 패널은 화면 안으로 밀리지만 꼬리는 아이콘을 따라간다.
    func test_화면_가장자리에서_패널이_밀려도_꼬리는_아이콘을_가리킨다() {
        let anchor = CGRect(x: 1380, y: 875, width: 24, height: 24)
        let layout = BubbleLayout(anchor: anchor, content: content, visible: visible)
        XCTAssertEqual(layout.frame.maxX, visible.maxX - BubbleLayout.screenMargin)
        XCTAssertEqual(layout.frame.minX + layout.arrowX, anchor.midX)
    }

    // 아이콘이 모서리보다 바깥이면 꼬리는 둥근 모서리 안쪽 끝에 멈춘다.
    func test_꼬리는_둥근_모서리를_침범하지_않는다() {
        let anchor = CGRect(x: 1420, y: 875, width: 20, height: 24)
        let layout = BubbleLayout(anchor: anchor, content: content, visible: visible)
        XCTAssertEqual(layout.arrowX, content.width - BubbleLayout.cornerRadius - BubbleLayout.arrowHalfWidth)
    }
}

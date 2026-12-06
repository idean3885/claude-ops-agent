import XCTest
@testable import PasswordsCore

/// 키체인 대화상자가 뜨는 동안 팝오버가 닫히면 결과와 다음 버튼을 보려고 다시 열어야 한다 (#1424).
final class PanelHoldTests: XCTestCase {
    func test_붙잡은_동안에는_닫지_않고_놓으면_닫을_수_있다() {
        var hold = PanelHold()
        XCTAssertTrue(hold.allowsClose)
        hold.begin()
        XCTAssertFalse(hold.allowsClose)
        XCTAssertTrue(hold.end())
        XCTAssertTrue(hold.allowsClose)
    }

    // 버튼을 연달아 눌러 붙잡기가 겹치면, 마지막으로 놓을 때만 다시 앞으로 가져온다.
    func test_겹친_붙잡기는_마지막에만_풀린다() {
        var hold = PanelHold()
        hold.begin()
        hold.begin()
        XCTAssertFalse(hold.end())
        XCTAssertFalse(hold.allowsClose)
        XCTAssertTrue(hold.end())
        XCTAssertTrue(hold.allowsClose)
    }

    // 붙잡지 않았는데 놓아도 음수가 되지 않는다. 음수가 되면 다음 붙잡기가 닫기를 막지 못한다.
    func test_붙잡지_않고_놓아도_상태가_깨지지_않는다() {
        var hold = PanelHold()
        XCTAssertFalse(hold.end())
        hold.begin()
        XCTAssertFalse(hold.allowsClose)
    }
}

import NookModules
import XCTest

/// 상단 바 아이콘은 한 번 누르면 열리고 다시 누르면 닫힌다 (docs/design/nook.md 팝오버, #1488).
final class PanelToggleTests: XCTestCase {
    private var toggle = PanelToggle()

    func test_닫혀_있을_때_누르면_열고_열려_있을_때_누르면_떠_있는_쪽을_닫는다() {
        XCTAssertEqual(toggle.click(pressedAt: 100), .open)
        toggle.opened(.module(.secrets))
        XCTAssertEqual(toggle.click(pressedAt: 110), .close(.module(.secrets)))
        toggle.opened(.shell)
        XCTAssertEqual(toggle.click(pressedAt: 120), .close(.shell))
    }

    // 모듈 팝오버는 아이콘을 누르는 순간을 바깥 클릭으로 보고 먼저 닫힌다. 다시 열면 아이콘으로는 닫을 수 없다.
    // 판정은 뗄 때 하므로 누른 채 오래 있어도 누른 순간과 비교한다.
    func test_아이콘을_눌러_모듈_팝오버가_먼저_닫혔으면_다시_열지_않는다() {
        toggle.opened(.module(.secrets))
        toggle.closed(.module(.secrets), at: 100.02)
        XCTAssertEqual(toggle.click(pressedAt: 100), .ignore)
    }

    // 누른 순간을 받지 못하면 뗀 순간이 들어온다. 보통의 클릭은 그래도 같은 클릭으로 본다.
    func test_뗀_순간만_알아도_바로_앞에_닫혔으면_다시_열지_않는다() {
        toggle.opened(.module(.secrets))
        toggle.closed(.module(.secrets), at: 100.02)
        XCTAssertEqual(toggle.click(pressedAt: 100.15), .ignore)
    }

    func test_다른_곳을_눌러_닫은_뒤_아이콘을_누르면_연다() {
        toggle.opened(.module(.secrets))
        toggle.closed(.module(.secrets), at: 100)
        XCTAssertEqual(toggle.click(pressedAt: 101), .open)
    }

    // 탭을 바꾸면 이전 모듈의 닫힘 신호가 셸 팝오버가 뜬 뒤에 올 수 있다. 그것으로 닫힌 줄 알면 다음 클릭이 닫지 못한다.
    func test_탭을_바꾼_뒤_늦게_온_이전_모듈의_닫힘은_지금_팝오버를_닫지_않는다() {
        toggle.opened(.module(.secrets))
        toggle.opened(.shell)
        toggle.closed(.module(.secrets), at: 100)
        XCTAssertEqual(toggle.click(pressedAt: 100.1), .close(.shell))
    }
}

/// 아이콘은 마지막에 쓴 탭을 연다 (#1488).
final class InitialTabTests: XCTestCase {
    func test_마지막에_쓴_탭을_연다() {
        XCTAssertEqual(PanelTab.initial(saved: ["tab": "capture"], installed: [.secrets, .capture]), .module(.capture))
        XCTAssertEqual(PanelTab.initial(saved: ["tab": "home"], installed: [.secrets]), .home)
    }

    func test_설치된_모듈이_없으면_관리_탭을_연다() {
        XCTAssertEqual(PanelTab.initial(saved: ["tab": "secrets"], installed: []), .home)
        XCTAssertEqual(PanelTab.initial(saved: [:], installed: []), .home)
    }

    func test_마지막에_쓴_모듈을_제거했거나_처음이면_설치된_첫_모듈을_연다() {
        XCTAssertEqual(PanelTab.initial(saved: ["tab": "secrets"], installed: [.capture]), .module(.capture))
        XCTAssertEqual(PanelTab.initial(saved: [:], installed: [.secrets, .capture]), .module(.secrets))
    }
}

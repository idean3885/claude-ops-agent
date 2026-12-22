import NookModules
import XCTest

/// 모든 앱이 셸의 같은 앱 화면(머리 · 상태 줄 · 단축키 · 시작 버튼)을 쓴다 (#1552).
/// Secrets 도 자기 팝오버를 그리지 않는다: 주 동작(입력)은 단축키와 금고 윈도우에 있고, 팝오버는 진입점이다.
final class ModulePageTests: XCTestCase {
    func test_어느_앱도_자기_팝오버를_그리지_않는다() {
        XCTAssertEqual(Module.all.filter(\.drawsPanel), [])
    }

    func test_Secrets_앱_화면의_시작_버튼은_금고_열기다() {
        XCTAssertEqual(Module.secrets.openTitle, "금고 열기")
    }
}

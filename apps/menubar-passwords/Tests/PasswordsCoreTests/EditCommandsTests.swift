import XCTest
@testable import PasswordsCore

/// 상단 바 전용 앱은 메인 메뉴의 키 할당이 없으면 편집 단축키가 입력칸에 닿지 않는다 (#1415).
final class EditCommandsTests: XCTestCase {
    func test_Command_V_가_붙여넣기로_간다() {
        let paste = EditCommands.all.first { $0.action == "paste:" }
        XCTAssertEqual(paste?.key, "v")
        XCTAssertEqual(paste?.shift, false)
    }

    // 복사 · 오려두기가 들어오면 입력칸에서 클립보드로 나가는 길이 생긴다 (ADR-0051).
    func test_들어오는_편집_동작만_두고_클립보드로_내보내는_동작은_두지_않는다() {
        XCTAssertEqual(Set(EditCommands.all.map(\.action)), ["undo:", "redo:", "paste:", "selectAll:"])
    }

    func test_같은_단축키가_두_동작에_걸리지_않는다() {
        let combos = EditCommands.all.map { "\($0.shift)-\($0.key)" }
        XCTAssertEqual(Set(combos).count, combos.count)
    }
}

import XCTest
@testable import NookCore

/// 상단 바 전용 앱은 메인 메뉴의 키 할당이 없으면 편집 단축키가 입력칸에 닿지 않는다 (#1415).
final class EditCommandsTests: XCTestCase {
    func test_Command_V_가_붙여넣기로_간다() {
        let paste = EditCommands.all.first { $0.action == "paste:" }
        XCTAssertEqual(paste?.key, "v")
        XCTAssertEqual(paste?.shift, false)
    }

    // 메모 · 계정처럼 보이는 값은 복사 · 오려두기 · 붙여넣기가 모두 되어야 한다 (#1552). 가린 비밀 칸은 macOS 가 복사를 막는다.
    func test_복사_오려두기_붙여넣기가_Command_C_X_V_로_간다() {
        let keys = Dictionary(uniqueKeysWithValues: EditCommands.all.map { ($0.action, $0.key) })
        XCTAssertEqual(keys["copy:"], "c")
        XCTAssertEqual(keys["cut:"], "x")
        XCTAssertEqual(keys["paste:"], "v")
        XCTAssertEqual(Set(EditCommands.all.map(\.action)), ["undo:", "redo:", "cut:", "copy:", "paste:", "selectAll:"])
    }

    func test_같은_단축키가_두_동작에_걸리지_않는다() {
        let combos = EditCommands.all.map { "\($0.shift)-\($0.key)" }
        XCTAssertEqual(Set(combos).count, combos.count)
    }
}

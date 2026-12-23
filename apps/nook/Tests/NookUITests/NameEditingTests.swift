import XCTest
@testable import NookUI

/// 목록에서 이름 바로 고치기 (#1571).
final class NameEditingTests: XCTestCase {
    private let id = UUID()
    private var saved: [String] = []

    private func make() -> NameEditing {
        let editing = NameEditing()
        editing.name = { [id] in $0 == id ? "이전 이름" : nil }
        editing.save = { [weak self] _, name in self?.saved.append(name) }
        return editing
    }

    // 상황: 이름을 고쳐 Return 을 누르면 입력란이 초점을 잃으며 취소도 불린다. 입력하다 Esc 나 다른 곳을 누르거나 비워 두기도 한다.
    // 기대: Return 으로 바꾼 이름만 한 번 저장된다. 취소 · 빈 이름 · 그대로인 이름은 저장하지 않는다.
    func test_바꾼_이름만_한_번_저장한다() {
        let editing = make()
        editing.begin(id)
        editing.text = " 새 이름 "
        editing.commit()
        editing.cancel()
        XCTAssertEqual(saved, ["새 이름"])

        for text in ["", "이전 이름"] {
            editing.begin(id)
            editing.text = text
            editing.commit()
            XCTAssertNil(editing.id)
        }
        editing.begin(id)
        editing.text = "버릴 이름"
        XCTAssertTrue(editing.cancel())
        editing.commit()
        XCTAssertFalse(editing.cancel(), "고치는 중이 아니면 Esc 는 윈도우를 닫는다")
        XCTAssertEqual(saved, ["새 이름"])
    }
}

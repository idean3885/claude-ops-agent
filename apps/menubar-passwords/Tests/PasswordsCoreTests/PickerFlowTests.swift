import XCTest
@testable import PasswordsCore

/// 항목 선택 창은 Enter · 더블클릭 하나로 「아이디 → Tab → 암호」를 입력한다 (#1421).
final class PickerFlowTests: XCTestCase {
    func test_Enter_는_수정_키와_관계없이_로그인_입력() {
        XCTAssertEqual(PickerFlow.action(for: "insertNewline:"), .typeLogin)
        // Shift-Return 은 insertLineBreak: 로 온다. 예전에는 「아이디+암호」, Return 은 「암호만」이었다.
        XCTAssertEqual(PickerFlow.action(for: "insertLineBreak:"), .typeLogin)
    }

    func test_화살표는_항목을_옮기고_Esc_는_닫는다() {
        XCTAssertEqual(PickerFlow.action(for: "moveDown:"), .move(1))
        XCTAssertEqual(PickerFlow.action(for: "moveUp:"), .move(-1))
        XCTAssertEqual(PickerFlow.action(for: "cancelOperation:"), .close)
    }

    func test_그_밖의_키는_검색_칸에_맡긴다() {
        XCTAssertEqual(PickerFlow.action(for: "insertText:"), .none)
        XCTAssertEqual(PickerFlow.action(for: "deleteBackward:"), .none)
    }

    func test_입력은_아이디_탭_암호_순서_하나() throws {
        let entry = CredentialEntry(host: try HostName(normalizing: "argocd.a.localhost"), username: "admin", password: "s3cret")
        XCTAssertEqual(PickerFlow.loginSteps(entry), [.text("admin"), .tab, .text("s3cret")])
    }
}

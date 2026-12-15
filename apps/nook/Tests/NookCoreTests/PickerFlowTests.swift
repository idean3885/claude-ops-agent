import XCTest
@testable import NookCore

/// 항목 선택 창 (#1421, #1466): Enter 는 입력 순서대로, Tab 은 칸 하나를 고르는 목록.
final class PickerFlowTests: XCTestCase {
    func test_Enter_는_수정_키와_관계없이_고른_줄을_실행한다() {
        XCTAssertEqual(PickerFlow.action(for: "insertNewline:"), .choose)
        // Shift-Return 은 insertLineBreak: 로 온다. 수정 키로 동작을 나누지 않는다.
        XCTAssertEqual(PickerFlow.action(for: "insertLineBreak:"), .choose)
    }

    // 칸 하나만 입력 · 복사하는 길은 Tab 으로 연다. Esc 는 칸 목록에서 항목 목록으로, 항목 목록에서 닫기로 간다.
    func test_Tab_은_칸_목록을_열고_Esc_는_한_단계_돌아간다() {
        XCTAssertEqual(PickerFlow.action(for: "insertTab:"), .openFields)
        XCTAssertEqual(PickerFlow.action(for: "cancelOperation:"), .back)
        XCTAssertEqual(PickerFlow.action(for: "insertBacktab:"), .back)
    }

    func test_화살표는_줄을_옮기고_그_밖의_키는_검색_칸에_맡긴다() {
        XCTAssertEqual(PickerFlow.action(for: "moveDown:"), .move(1))
        XCTAssertEqual(PickerFlow.action(for: "moveUp:"), .move(-1))
        XCTAssertEqual(PickerFlow.action(for: "insertText:"), .none)
        XCTAssertEqual(PickerFlow.action(for: "deleteBackward:"), .none)
    }

    // 칸 목록은 칸마다 입력 · 복사 두 줄이다. 그때그때 다른 값을 넣는 자리에 칸 하나만 넣을 수 있어야 한다.
    func test_칸_목록은_칸마다_입력과_복사를_준다() throws {
        let item = try webItem().item
        XCTAssertEqual(PickerFlow.fieldActions(item), [.type(fieldName: "아이디"), .copy(fieldName: "아이디"),
                                                       .type(fieldName: "암호"), .copy(fieldName: "암호")])
        XCTAssertEqual(PickerFlow.fieldActions(item).map(\.label), ["아이디 입력", "아이디 복사", "암호 입력", "암호 복사"])
    }

    // 앞 앱이 데스크톱 도구면 그 도구의 항목을 위에 둬야 Enter 한 번으로 맞는 항목을 고른다. 나머지 순서는 그대로다.
    func test_앞_앱과_번들_ID_가_같은_도구_항목을_위에_둔다() throws {
        let web = try webItem(environment: "a", name: "웹")
        let otherTool = toolItem(bundleID: "com.example.other", environment: "b", name: "다른 도구")
        let mine1 = toolItem(bundleID: "com.example.tool", environment: "c", name: "도구 1")
        let mine2 = toolItem(bundleID: "com.example.tool", environment: "c", name: "도구 2")
        let items = [mine2, web, otherTool, mine1].map(\.item)
        XCTAssertEqual(PickerFlow.ordered(items, frontBundleID: "com.example.tool").map(\.name), ["도구 1", "도구 2", "웹", "다른 도구"])
        XCTAssertEqual(PickerFlow.ordered(items, frontBundleID: "com.example.unknown").map(\.name), ["웹", "다른 도구", "도구 1", "도구 2"])
        XCTAssertEqual(PickerFlow.ordered(items, frontBundleID: nil).map(\.name), ["웹", "다른 도구", "도구 1", "도구 2"])
    }

    // 목적지가 같은 항목이 여럿이면 이름 · 환경으로 찾아 고른다. 목적지는 줄에 안 보여도 찾고, 값으로는 찾지 않는다.
    func test_검색은_환경_이름_목적지에서만_찾는다() throws {
        let admin = try webItem(environment: "prod", name: "관리자").item
        let reader = try webItem(environment: "dev", name: "읽기").item
        XCTAssertEqual(PickerFlow.filter([admin, reader], query: "PROD").map(\.name), ["관리자"])
        XCTAssertEqual(PickerFlow.filter([admin, reader], query: "login.dev").count, 2)
        XCTAssertEqual(PickerFlow.filter([admin, reader], query: "dummy-user"), [])
    }

    // 목록 줄은 북마크처럼 환경 · 이름만 보인다(#1472). 주소를 기억하지 않으려고 이름을 붙였는데 주소가 붙으면 줄이 길어진다.
    func test_목록_줄은_목적지를_덧붙이지_않고_환경과_이름만_보인다() throws {
        XCTAssertEqual(PickerFlow.label(try webItem(environment: "prod", name: "관리자").item), "prod · 관리자")
        XCTAssertEqual(PickerFlow.label(toolItem(bundleID: "com.example.tool", environment: "", name: "도구").item), "도구")
    }
}

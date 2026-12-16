import XCTest
@testable import NookCore

/// 「암호 앱에도 있음」 표시와 안내 (#1509). 실패 메시지에 값을 싣지 않는다.
final class PasswordsAppNoticeTests: XCTestCase {
    private func marked(_ name: String = "콘솔") throws -> ItemDraft {
        var draft = try webItem(name: name)
        draft.item.inPasswordsApp = true
        return draft
    }

    /// 편집 화면처럼 한 필드의 값만 바꿔 저장한다.
    private func rotate(_ fieldName: String, of id: UUID, in contents: VaultContents, to value: String) throws -> VaultContents {
        var form = RegisterForm.replacing(try XCTUnwrap(contents.item(id: id)), in: contents)
        let index = try XCTUnwrap(form.fields.firstIndex { $0.name == fieldName })
        form.fields[index].value = value
        var next = contents
        try next.save(try form.build())
        return next
    }

    // 상황: 새 항목을 등록하며 아무것도 고르지 않았다.
    // 기대: 표시는 꺼져 있고 안내도 없다.
    func test_기본은_꺼져_있고_안내하지_않는다() throws {
        XCTAssertFalse(RegisterForm.new.inPasswordsApp)
        XCTAssertNil(PasswordsAppNotice.make(before: VaultContents(), after: try vaultContents(try webItem())))
    }

    // 상황: 항목에 표시를 처음 켰다.
    // 기대: 암호 앱에 무엇을 넣을지 한 번 안내하고, 그대로 다시 저장하면 안내하지 않는다.
    func test_처음_켜면_넣을_것을_안내한다() throws {
        let contents = try vaultContents(try marked())
        let notice = try XCTUnwrap(PasswordsAppNotice.make(before: VaultContents(), after: contents))
        XCTAssertEqual(notice.title, "암호 앱에도 넣어 주세요.")
        XCTAssertTrue(notice.detail.contains("dev/콘솔"))
        XCTAssertNil(PasswordsAppNotice.make(before: contents, after: contents))
    }

    // 상황: 이미 금고에 있던 항목의 편집 화면에서 표시를 켜고 저장했다. 값은 그대로다.
    // 기대: 새 항목과 같이 넣을 것을 안내하고, 조회 화면에 표시가 보인다. 안내가 없으면 켜기만 하고 암호 앱에 넣는 것을 잊는다.
    // 표시가 보이지 않으면 어느 항목이 암호 앱에도 있는지 편집 화면을 열어야 안다.
    func test_있던_항목에_표시를_켜도_넣을_것을_안내하고_조회_화면에_보인다() throws {
        let draft = try webItem()
        let before = try vaultContents(draft)
        XCTAssertNil(ItemOverview.make(draft.item, in: before, at: Date()).passwordsApp)
        var form = RegisterForm.replacing(draft.item, in: before)
        form.inPasswordsApp = true
        var after = before
        try after.save(try form.build())
        XCTAssertEqual(PasswordsAppNotice.make(before: before, after: after)?.title, "암호 앱에도 넣어 주세요.")
        let saved = try XCTUnwrap(after.item(id: draft.item.id))
        XCTAssertNotNil(ItemOverview.make(saved, in: after, at: Date()).passwordsApp)
    }

    // 상황: 표시한 항목의 계정만 바꿔 저장했다.
    // 기대: 계정 필드를 알린다. 암호만 보면 암호 앱에 이전 계정이 남아 모바일 로그인이 막힌다.
    func test_계정을_바꿔도_바뀐_필드를_알린다() throws {
        let draft = try marked()
        let before = try vaultContents(draft)
        let after = try rotate("아이디", of: draft.item.id, in: before, to: "dummy-user-2")
        let notice = try XCTUnwrap(PasswordsAppNotice.make(before: before, after: after))
        XCTAssertEqual(notice.title, "암호 앱도 고쳐 주세요.")
        XCTAssertTrue(notice.detail.contains("dev/콘솔 › 아이디"))
        XCTAssertFalse(notice.detail.contains("› 암호"))
    }

    // 상황: 표시한 항목의 암호를 편집 화면에서 바꿔 저장했다.
    // 기대: 바뀐 필드만 이름으로 알리고 값은 싣지 않는다. 표시는 저장 뒤에도 남는다.
    func test_암호를_바꾸면_바뀐_필드를_알린다() throws {
        let draft = try marked()
        let before = try vaultContents(draft)
        let after = try rotate("암호", of: draft.item.id, in: before, to: fixtureValue(9))
        let notice = try XCTUnwrap(PasswordsAppNotice.make(before: before, after: after))
        XCTAssertEqual(notice.title, "암호 앱도 고쳐 주세요.")
        XCTAssertTrue(notice.detail.contains("dev/콘솔 › 암호"))
        XCTAssertFalse(notice.detail.contains("아이디"))
        XCTAssertFalse(notice.detail.contains(fixtureValue(9)))
        XCTAssertEqual(after.item(id: draft.item.id)?.inPasswordsApp, true)
    }

    // 상황: 표시하지 않은 항목에서 값을 바꿨는데, 표시한 항목이 같은 값을 가리킨다.
    // 기대: 표시한 항목의 필드를 알린다. 알리지 않으면 모바일에는 이전 암호가 남는다.
    func test_함께_바뀐_다른_항목도_알린다() throws {
        let source = try webItem(name: "원본")
        var target = try marked("모바일")
        var contents = try vaultContents(source)
        let shared = try XCTUnwrap(source.item.field(named: "암호")).valueID
        let index = try XCTUnwrap(target.item.fields.firstIndex { $0.name == "암호" })
        let replaced = target.item.fields[index].valueID
        target.item.fields[index].valueID = shared
        target.values.removeAll { $0.id == replaced }
        try contents.save(target)
        let after = try rotate("암호", of: source.item.id, in: contents, to: fixtureValue(9))
        let notice = try XCTUnwrap(PasswordsAppNotice.make(before: contents, after: after))
        XCTAssertTrue(notice.detail.contains("dev/모바일 › 암호"))
        XCTAssertFalse(notice.detail.contains("원본"))
    }

    // 상황: 표시한 항목의 메모 · 필드 이름만 고쳤다.
    // 기대: 암호 앱에서 고칠 것이 없어 알리지 않는다.
    func test_값이_그대로면_알리지_않는다() throws {
        let draft = try marked()
        let before = try vaultContents(draft)
        var form = RegisterForm.replacing(draft.item, in: before)
        form.memo = "메모"
        form.renameField(at: 1, to: "비밀번호")
        var after = before
        try after.save(try form.build())
        XCTAssertNil(PasswordsAppNotice.make(before: before, after: after))
    }

    // 상황: 표시한 항목에서 암호 필드를 없애고 시크릿만 남겼다.
    // 기대: 체크박스가 사라지고 표시도 꺼진다. 남으면 끌 수 없는 표시가 된다.
    func test_암호_필드가_없으면_표시를_두지_않는다() throws {
        var form = RegisterForm.new
        form.name = "api"
        form.fields[0].name = "token"
        form.fields[0].value = fixtureValue(3)
        form.inPasswordsApp = true
        XCTAssertTrue(form.offersPasswordsApp)
        form.fields[0].purpose = .secret
        XCTAssertFalse(form.offersPasswordsApp)
        XCTAssertFalse(try form.build().item.inPasswordsApp)
    }

    // 상황: 이 표시가 없던 이전 금고를 연다.
    // 기대: 꺼진 것으로 읽는다. 읽지 못하면 금고가 열리지 않는다.
    func test_이전_금고는_꺼진_것으로_읽는다() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: try JSONEncoder().encode(try marked().item)) as? [String: Any])
        object.removeValue(forKey: "inPasswordsApp")
        let item = try JSONDecoder().decode(VaultItem.self, from: try JSONSerialization.data(withJSONObject: object))
        XCTAssertFalse(item.inPasswordsApp)
    }
}

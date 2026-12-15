import XCTest
@testable import NookCore

/// 항목 모델 (ADR-0053 「도메인」 항목 · 필드 · 목적지 · 입력 순서).
final class VaultItemTests: XCTestCase {
    // 금고 본문은 JSON 이다. 저장한 항목을 다시 열면 칸 · 값 · 목적지 · 입력 순서가 그대로여야 단축키가 같은 값을 같은 순서로 입력한다.
    func test_금고_본문으로_저장한_항목과_값과_보류는_그대로_되살아난다() throws {
        let web = try webItem()
        let tool = toolItem(bundleID: "com.example.tool", name: "도구 계정")
        var bare = ItemDraft(item: VaultItem(environment: "", name: "토큰", destination: .none, fields: [], inputOrder: []))
        bare.addText("키", fixtureValue(3))
        var contents = try vaultContents(web, tool, bare)
        contents.pending = [PendingSecret(valueID: web.item.fields[1].valueID, value: fixtureValue(4))]
        let decoded = try JSONDecoder().decode(VaultContents.self, from: try JSONEncoder().encode(contents))
        XCTAssertEqual(decoded, contents)
        XCTAssertEqual(decoded.formatVersion, VaultContents.currentFormatVersion)
    }

    // 항목 · 칸 · 값 · 보류 · 타이핑 단계를 실수로 보간 · print · dump 해도 로그에 값이 남지 않아야 한다(값을 로그에 남기지 않는다).
    func test_항목과_값을_문자열로_바꿔도_값이_나오지_않는다() throws {
        let draft = try webItem(password: fixtureValue(90))
        let contents = try vaultContents(draft)
        let pending = PendingSecret(valueID: draft.item.fields[1].valueID, value: fixtureValue(91))
        let steps = try contents.typingSteps(for: draft.item)
        let resolved = try contents.resolvedFields(of: draft.item)
        var outputs: [String] = []
        for value in [draft.item as Any, draft.item.fields[1] as Any, draft as Any, draft.values[1] as Any, resolved[0] as Any,
                      resolved[1] as Any, pending as Any, steps[2] as Any, contents as Any] {
            var dumped = ""
            dump(value, to: &dumped)
            outputs += ["\(value)", String(describing: value), String(reflecting: value), dumped]
        }
        for output in outputs {
            for secret in [fixtureValue(90), fixtureValue(91), "dummy-user"] {
                XCTAssertFalse(output.contains(secret), "값이 문자열 출력에 나왔다")
            }
        }
        XCTAssertTrue("\(draft.item)".contains("login.dev.example.com"))
        XCTAssertTrue("\(draft.item)".contains("암호"))
    }

    // 웹 로그인 폼은 아이디 칸에서 시작한다. 웹 목적지의 기본 입력 순서는 아이디 → Tab → 암호다.
    func test_웹_목적지의_기본_칸과_입력_순서는_아이디_탭_암호다() {
        XCTAssertEqual([WebDefaults.usernameField, WebDefaults.passwordField], ["아이디", "암호"])
        XCTAssertEqual(WebDefaults.inputOrder, [.field(name: "아이디"), .tab, .field(name: "암호")])
    }

    // 입력 순서는 항목마다 다르다. 칸 · Tab · Enter 를 늘어놓은 대로 타이핑해야 도구마다 다른 폼을 채운다.
    func test_입력_순서대로_칸_값과_Tab_Enter_를_타이핑한다() throws {
        var draft = try webItem()
        draft.addText("앱키", fixtureValue(5), purpose: .appKey)
        draft.item.inputOrder = [.field(name: "앱키"), .enter, .field(name: "아이디"), .tab, .field(name: "암호"), .enter]
        let contents = try vaultContents(draft)
        XCTAssertEqual(try contents.typingSteps(for: draft.item),
                       [.text(fixtureValue(5)), .enter, .text("dummy-user"), .tab, .text(fixtureValue(1)), .enter])
    }

    // 순서가 없는 칸을 가리키면 일부만 입력하지 않고 아무것도 입력하지 않는다.
    func test_순서가_없는_칸을_가리키면_타이핑_단계를_만들지_않는다() throws {
        let draft = try webItem()
        let contents = try vaultContents(draft)
        var item = draft.item
        item.inputOrder = [.field(name: "아이디"), .tab, .field(name: "없는 칸")]
        XCTAssertThrowsError(try contents.typingSteps(for: item)) { XCTAssertEqual($0 as? VaultItem.Rejection, .unknownFieldInOrder) }
    }

    // 입력 순서는 칸을 이름으로 가리킨다. 이름이 비거나 겹치면 어느 칸을 입력할지 정해지지 않는다. 칸은 하나 이상이다.
    func test_칸이_없거나_칸_이름이_비거나_겹치면_저장하지_않는다() throws {
        var item = try webItem().item
        item.fields = []
        item.inputOrder = []
        XCTAssertThrowsError(try item.validate()) { XCTAssertEqual($0 as? VaultItem.Rejection, .noFields) }
        let value = VaultValue.text("", isSecret: true)
        item.fields = [.init(name: " ", purpose: .general, valueID: value.id)]
        XCTAssertThrowsError(try item.validate()) { XCTAssertEqual($0 as? VaultItem.Rejection, .emptyFieldName) }
        item.fields = [.init(name: "키", purpose: .password, valueID: value.id), .init(name: "키", purpose: .password, valueID: value.id)]
        XCTAssertThrowsError(try item.validate()) { XCTAssertEqual($0 as? VaultItem.Rejection, .duplicateFieldName) }
        var contents = VaultContents()
        XCTAssertThrowsError(try contents.save(item, values: [value]))
        XCTAssertEqual(contents.items, [])
        XCTAssertEqual(contents.values, [])
    }

    // 한 목적지에 항목이 여럿일 수 있다. 같은 호스트로 둘을 저장하면 둘 다 남는다.
    func test_같은_목적지에_항목을_여럿_둔다() throws {
        var contents = VaultContents()
        try contents.save(try webItem(name: "관리자"))
        try contents.save(try webItem(name: "읽기 전용"))
        XCTAssertEqual(contents.items.map(\.name), ["관리자", "읽기 전용"])
    }
}

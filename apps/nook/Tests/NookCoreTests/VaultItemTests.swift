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

    // Tab · Enter 의 자리는 항목마다 다르다. 그 자리를 지켜야 도구마다 다른 폼을 채우고, 칸은 화면에 보이는 순서대로 친다.
    func test_화면_순서대로_칸_값과_Tab_Enter_를_타이핑한다() throws {
        var draft = try webItem()
        draft.addText("앱키", fixtureValue(5), purpose: .appKey)
        draft.item.inputOrder = [.field(name: "앱키"), .enter, .field(name: "아이디"), .tab, .field(name: "암호"), .enter]
        let contents = try vaultContents(draft)
        XCTAssertEqual(try contents.typingSteps(for: draft.item),
                       [.text("dummy-user"), .enter, .text(fixtureValue(1)), .tab, .text(fixtureValue(5)), .enter])
    }

    // 상황: 이전 버전의 편집 화면에서 줄을 옮겨 저장했다. 화면은 바뀐 순서인데 저장된 입력 순서는 이전 그대로다.
    // 기대: 다시 저장하지 않아도 화면 순서대로 친다. 이전 순서로 치면 암호가 아이디 입력란에 들어가 화면에 보인다.
    func test_이미_순서가_어긋난_항목도_화면_순서대로_친다() throws {
        var draft = try webItem()
        draft.item.fields.reverse()
        XCTAssertEqual(draft.item.inputOrder, WebDefaults.inputOrder)
        let contents = try vaultContents(draft)
        let expected: [TypingStep] = [.text(fixtureValue(1)), .tab, .text("dummy-user")]
        XCTAssertEqual(try contents.typingSteps(for: draft.item), expected)
        let request = DeliveryRequest(item: draft.item, adapter: .typing, action: "type", arguments: [])
        XCTAssertEqual(try TypingAdapter.steps(request, fields: try contents.resolvedFields(of: draft.item)), expected, "실제 입력이 거치는 길")
    }

    // 타이핑하지 않기로 한 칸은 화면에 있어도 치지 않는다. 같은 칸을 두 번 치는 순서는 맞춰 채울 수 없어 그대로 둔다.
    func test_순서에서_뺀_칸은_치지_않고_두_번_치는_순서는_그대로다() throws {
        var draft = try webItem()
        draft.addText("앱키", fixtureValue(5), purpose: .appKey)
        draft.item.inputOrder = [.field(name: "앱키"), .tab, .field(name: "아이디")]
        XCTAssertEqual(draft.item.typingOrder, [.field(name: "아이디"), .tab, .field(name: "앱키")])
        draft.item.inputOrder = [.field(name: "암호"), .tab, .field(name: "아이디"), .tab, .field(name: "암호")]
        XCTAssertEqual(draft.item.typingOrder, draft.item.inputOrder)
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

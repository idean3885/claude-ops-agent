import NookModules
import XCTest
@testable import NookCore

/// 단축키 입력 · 조회 화면 복사 (docs/design/secrets.md 「흐름」 단축키 입력, #1507).
/// 단축키는 관리 윈도우를 열고 앞 앱을 기억한다. 입력은 항목 줄의 「입력」으로만 하고, 복사는 조회 화면의 텍스트 필드만 한다.
/// 실패 메시지에 값을 싣지 않는다: 값은 비교 대상에 넣지 않는다.
final class ItemInputTests: XCTestCase {
    private let clock = TestClock()
    private let own = AppIdentity(pid: 100, bundleID: "io.github.idean3885.nook")
    private let browser = AppIdentity(pid: 200, bundleID: "com.example.browser")
    private let shell = NookPaths.shellBundleID

    // MARK: 「입력」 버튼

    // 상황: 입력란에 커서를 둔 채 단축키로 관리 윈도우를 열었다.
    // 기대: 입력 순서가 있는 항목 줄의 「입력」을 누를 수 있다. 누를 수 없으면 단축키 한 번으로 입력하는 흐름이 끊긴다.
    func test_단축키로_연_관리_윈도우에서는_입력을_누를_수_있다() throws {
        let item = try webItem().item
        XCTAssertEqual(InputButton.of(item, hasTarget: true), .enabled)
    }

    // 상황: 상단 바 아이콘 · Finder 로 관리 윈도우를 열어 입력할 앱을 모른다.
    // 기대: 「입력」은 보이되 꺼져 있고, 단축키로 열면 누를 수 있다고 알린다. 켜져 있으면 어느 앱에 칠지 모르는 채 값이 나간다.
    func test_입력할_앱을_모르면_입력은_꺼지고_사유를_알린다() throws {
        let button = InputButton.of(try webItem().item, hasTarget: false)
        XCTAssertEqual(button, .disabled)
        XCTAssertTrue(button.help(hotKey: "⌃⌥⌘L").contains("⌃⌥⌘L 로 이 윈도우를 열면"))
    }

    // 상황: 항목을 지워 「삭제 예정」으로 둔 채 목록에 남아 있다.
    // 기대: 그 줄에는 「입력」이 없다. 지우려던 자격 증명이 다시 앞 앱에 들어가면 안 된다.
    func test_삭제_예정_항목에는_입력이_없다() throws {
        let draft = try webItem()
        var contents = try vaultContents(draft)
        contents.delete(id: draft.item.id, at: clock.now)
        let deleted = try XCTUnwrap(contents.item(id: draft.item.id))
        XCTAssertEqual(InputButton.of(deleted, hasTarget: true), .hidden)
    }

    // 상황: PEM 같은 파일 키만 담은 항목이 목록에 있다.
    // 기대: 타이핑할 텍스트 필드가 없어 「입력」이 없다. 파일 키 내용은 앞 앱에 타이핑하지 않는다(#1479).
    func test_파일_키만_있는_항목에는_입력이_없다() throws {
        var draft = ItemDraft(item: VaultItem(environment: "", name: "server", destination: .none, fields: [], inputOrder: []))
        draft.addFile("키1", contents: dummyKeyFile(), fileName: "server.pem")
        let contents = try vaultContents(draft)
        let item = try XCTUnwrap(contents.item(id: draft.item.id))
        XCTAssertEqual(InputButton.of(item, hasTarget: true), .hidden)
    }

    // 상황: 입력 순서에 Tab · Enter 만 남은 항목이 있다(필드를 지워 순서에서 빠졌다).
    // 기대: 칠 필드가 없어 「입력」이 없다. 누르면 앞 앱에 Enter 만 쳐서 사람이 모르는 제출이 일어난다.
    func test_입력_순서에_필드가_없으면_입력이_없다() throws {
        var draft = ItemDraft(item: VaultItem(environment: "", name: "빈 순서", destination: .none, fields: [], inputOrder: [.tab, .enter]))
        draft.addText("메모", "dummy-note", isSecret: false)
        XCTAssertEqual(InputButton.of(draft.item, hasTarget: true), .hidden)
    }

    // 상황: 같은 항목 목록을 팝오버와 관리 윈도우가 함께 그린다.
    // 기대: 「입력」은 관리 윈도우 목록에만 있다. 팝오버는 아이콘으로 연 것이라 입력할 앱이 없다.
    func test_입력은_관리_윈도우_목록에만_둔다() throws {
        let item = try webItem().item
        XCTAssertEqual(ItemListRow.rows([item], at: clock.now).map(\.input), [.hidden])
        XCTAssertEqual(ItemListRow.rows([item], at: clock.now, inputTarget: true).map(\.input), [.enabled])
        XCTAssertEqual(ItemListRow.rows([item], at: clock.now, inputTarget: false).map(\.input), [.disabled])
    }

    // MARK: 단축키 때 앞 앱 기억

    // 상황: 다른 앱의 입력란에 커서를 둔 채 단축키를 누른다.
    // 기대: 그 앱을 입력할 앱으로 기억한다. 「입력」이 칠 곳이 그 앱이다.
    func test_단축키를_누를_때_앞에_있던_다른_앱을_기억한다() {
        XCTAssertEqual(InputTarget.decide(front: browser, own: own, shellBundleID: shell), .remember)
    }

    // 상황: 관리 윈도우가 이미 앞에 있는데 단축키를 다시 누른다.
    // 기대: 앞서 기억한 앱을 그대로 둔다. 자신을 기억하면 「입력」이 Nook 의 입력란에 값을 치고, 지우면 입력하려던 사람이 처음부터 다시 해야 한다.
    func test_관리_윈도우가_앞이면_기억한_앱을_그대로_둔다() {
        XCTAssertEqual(InputTarget.decide(front: own, own: own, shellBundleID: shell), .keep)
        XCTAssertEqual(InputTarget.decide(front: AppIdentity(pid: 101, bundleID: own.bundleID), own: own, shellBundleID: shell), .keep)
    }

    // 상황: 셸의 팝오버에서 「관리 열기」를 눌러 셸이 앞에 있다.
    // 기대: 셸을 입력할 앱으로 기억하지 않는다. 아이콘으로 연 것과 같아 「입력」이 꺼진다.
    func test_셸이_앞이면_기억하지_않는다() {
        XCTAssertEqual(InputTarget.decide(front: AppIdentity(pid: 300, bundleID: shell), own: own, shellBundleID: shell), .forget)
        XCTAssertEqual(InputTarget.decide(front: nil, own: own, shellBundleID: shell), .forget)
    }

    // MARK: 「입력」 뒤 앞 앱 대조

    // 상황: 「입력」을 눌러 Nook 윈도우가 내려가고 기억한 앱이 다시 앞에 왔다.
    // 기대: 타이핑한다.
    func test_기억한_앱이_그대로_앞이면_타이핑한다() {
        XCTAssertEqual(InputDecision.decide(remembered: browser, current: browser, own: own), .type)
        XCTAssertNil(InputDecision.type.notice(hotKey: "⌃⌥⌘L"))
    }

    // 상황: Nook 윈도우가 내려간 뒤 메신저가 앞에 있다.
    // 기대: 타이핑하지 않고 사유를 알린다. 치면 암호가 대화창에 들어가고, 알리지 않으면 사람은 왜 안 됐는지 모른다.
    func test_앞_앱이_바뀌었으면_입력하지_않고_알린다() {
        let messenger = AppIdentity(pid: 300, bundleID: "com.example.messenger")
        let decision = InputDecision.decide(remembered: browser, current: messenger, own: own)
        XCTAssertEqual(decision, .frontAppChanged)
        XCTAssertEqual(decision.notice(hotKey: "⌃⌥⌘L")?.title, "입력하지 않았습니다.")
        XCTAssertEqual(InputDecision.decide(remembered: browser, current: own, own: own), .frontAppChanged)
    }

    // 상황: 입력할 앱을 기억하지 않은 채 「입력」에 닿았다.
    // 기대: 타이핑하지 않고 단축키부터 다시 하라고 알린다.
    func test_기억한_앱이_없으면_입력하지_않고_알린다() {
        let decision = InputDecision.decide(remembered: nil, current: browser, own: own)
        XCTAssertEqual(decision, .noTarget)
        XCTAssertTrue(decision.notice(hotKey: "⌃⌥⌘L")?.detail.contains("⌃⌥⌘L 부터") == true)
    }

    // MARK: 조회 화면 복사

    // 상황: 텍스트 필드와 파일 키가 함께 있는 항목의 조회 화면을 연다.
    // 기대: 텍스트 필드 줄에만 「복사」가 있다. 파일 키를 복사하면 키 내용이 클립보드 · 기록에 남는다(#1479).
    func test_복사는_텍스트_필드에만_둔다() throws {
        var draft = ItemDraft(item: VaultItem(environment: "", name: "server", destination: .none, fields: [],
                                              inputOrder: [.field(name: "user")]))
        draft.addText("user", "dummy-user", isSecret: false)
        draft.addFile("키2", contents: dummyKeyFile(), fileName: "server.pem")
        let contents = try vaultContents(draft)
        let item = try XCTUnwrap(contents.item(id: draft.item.id))
        let overview = ItemOverview.make(item, in: contents, at: clock.now)
        XCTAssertEqual(overview.fields.map(\.name), ["user", "키2"])
        XCTAssertEqual(overview.fields.map(\.canCopy), [true, false])
    }

    // 상황: 삭제 예정 항목의 조회 화면이 열려 있다.
    // 기대: 어느 필드에도 「복사」가 없다. 지우려던 자격 증명을 꺼낼 길을 남기지 않는다.
    func test_삭제_예정_항목은_복사하지_않는다() throws {
        let draft = try webItem()
        var contents = try vaultContents(draft)
        contents.delete(id: draft.item.id, at: clock.now)
        let item = try XCTUnwrap(contents.item(id: draft.item.id))
        XCTAssertEqual(ItemOverview.make(item, in: contents, at: clock.now).fields.map(\.canCopy), [false, false])
    }

    // MARK: 목록 이름

    // 목록 줄은 북마크처럼 환경 · 이름만 보인다(#1472). 주소를 기억하지 않으려고 이름을 붙였는데 주소가 붙으면 줄이 길어진다.
    func test_목록_줄은_목적지를_덧붙이지_않고_환경과_이름만_보인다() throws {
        XCTAssertEqual(ItemLabel.text(try webItem(environment: "prod", name: "관리자").item), "prod · 관리자")
        XCTAssertEqual(ItemLabel.text(toolItem(bundleID: "com.example.tool", environment: "", name: "도구").item), "도구")
    }
}

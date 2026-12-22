import NookModules
import XCTest
@testable import NookCore

/// 단축키 입력 · 조회 화면 복사 (docs/design/secrets.md 「흐름」 단축키 입력, #1507).
/// 금고 윈도우를 단축키 · 탭 · Finder 중 어디로 열든 바로 전에 쓰던 앱에 입력한다. 입력은 항목 줄의 「입력」으로만 하고, 복사는 조회 화면의 텍스트 필드만 한다.
/// 실패 메시지에 값을 싣지 않는다: 값은 비교 대상에 넣지 않는다.
final class ItemInputTests: XCTestCase {
    private let clock = TestClock()
    private let own = AppIdentity(pid: 100, bundleID: "io.github.idean3885.nook")
    private let browser = AppIdentity(pid: 200, bundleID: "com.example.browser")
    private let nook = Set(Module.all.map(\.bundleID) + [NookPaths.shellBundleID])

    // MARK: 「입력」 버튼

    // 상황: 금고 윈도우를 단축키 · 탭 · Finder 중 하나로 열었다.
    // 기대: 입력 순서가 있는 항목 줄의 「입력」은 늘 누를 수 있다. 여는 방법에 따라 꺼지면 사람은 왜 꺼졌는지 모른다.
    func test_관리_윈도우를_어디서_열든_입력을_누를_수_있다() throws {
        XCTAssertEqual(InputButton.of(try webItem().item), .enabled)
    }

    // 상황: 항목을 지워 「삭제 예정」으로 둔 채 목록에 남아 있다.
    // 기대: 그 줄에는 「입력」이 없다. 지우려던 자격 증명이 다시 앞 앱에 들어가면 안 된다.
    func test_삭제_예정_항목에는_입력이_없다() throws {
        let draft = try webItem()
        var contents = try vaultContents(draft)
        contents.delete(id: draft.item.id, at: clock.now)
        let deleted = try XCTUnwrap(contents.item(id: draft.item.id))
        XCTAssertEqual(InputButton.of(deleted), .hidden)
    }

    // 상황: PEM 같은 파일 키만 담은 항목이 목록에 있다(입력 순서는 비어 있다). 키 입력 프롬프트에 키를 넣으려 한다.
    // 기대: 「입력」이 있고 그 키를 붙여 넣는다(#1544). 없으면 키 파일이 없는 사람은 키를 프롬프트에 넣을 길이 없다.
    func test_파일_키만_있는_항목은_입력으로_키를_붙여_넣는다() throws {
        let pem = "-----BEGIN TEST KEY-----\n\(fixtureValue(3))\n-----END TEST KEY-----"
        var draft = ItemDraft(item: VaultItem(environment: "", name: "server", destination: .none, fields: [], inputOrder: []))
        draft.addFile("키1", contents: Data(pem.utf8), fileName: "server.pem")
        let contents = try vaultContents(draft)
        let item = try XCTUnwrap(contents.item(id: draft.item.id))
        XCTAssertEqual(InputButton.of(item), .enabled)
        // 마지막 줄바꿈이 없던 키도 줄바꿈을 붙여 보낸다. 줄 단위로 읽는 프롬프트가 END 줄을 받는다.
        XCTAssertEqual(try contents.typingSteps(for: item), [.paste(pem + "\n")])
    }

    // 상황: 텍스트 칸과 파일 키가 함께 있는 항목을 「입력」한다.
    // 기대: 파일 키는 붙여 넣지 않는다. 붙이면 키가 다음 입력란(웹 로그인 칸 등)에 들어간다.
    func test_텍스트_칸과_섞인_파일_키는_입력하지_않는다() throws {
        var draft = ItemDraft(item: VaultItem(environment: "", name: "server", destination: .none, fields: [],
                                              inputOrder: [.field(name: "user")]))
        draft.addText("user", fixtureValue(1))
        draft.addFile("키1", contents: dummyKeyFile(), fileName: "server.pem")
        let contents = try vaultContents(draft)
        let item = try XCTUnwrap(contents.item(id: draft.item.id))
        XCTAssertEqual(try contents.typingSteps(for: item), [.text(fixtureValue(1))])
    }

    // 상황: 입력 순서에 Tab · Enter 만 남은 항목이 있다(필드를 지워 순서에서 빠졌다).
    // 기대: 칠 필드가 없어 「입력」이 없다. 누르면 앞 앱에 Enter 만 쳐서 사람이 모르는 제출이 일어난다.
    func test_입력_순서에_필드가_없으면_입력이_없다() throws {
        var draft = ItemDraft(item: VaultItem(environment: "", name: "빈 순서", destination: .none, fields: [], inputOrder: [.tab, .enter]))
        draft.addText("메모", "dummy-note", isSecret: false)
        XCTAssertEqual(InputButton.of(draft.item), .hidden)
    }

    // 상황: 같은 항목 목록을 팝오버와 금고 윈도우가 함께 그린다.
    // 기대: 「입력」은 금고 윈도우 목록에만 있다. 팝오버 목록은 항목을 여는 자리다.
    func test_입력은_관리_윈도우_목록에만_둔다() throws {
        let item = try webItem().item
        XCTAssertEqual(ItemListRow.rows([item], at: clock.now).map(\.input), [.hidden])
        XCTAssertEqual(ItemListRow.rows([item], at: clock.now, showsInput: true).map(\.input), [.enabled])
    }

    // MARK: 바로 전에 쓰던 앱 기억

    // 상황: 다른 앱이 앞으로 온다.
    // 기대: 그 앱을 입력할 앱으로 기억한다. 「입력」이 칠 곳이 그 앱이다.
    func test_앞에_온_다른_앱을_기억한다() {
        XCTAssertTrue(InputTarget.remembers(browser, own: own, nookBundleIDs: nook))
        XCTAssertTrue(InputTarget.remembers(AppIdentity(pid: 201, bundleID: nil), own: own, nookBundleIDs: nook))
    }

    // 상황: 브라우저를 쓰다가 상단 바의 탭 · 금고 윈도우 · 화면 캡처를 연다.
    // 기대: Nook 의 앱은 기억하지 않아 브라우저가 그대로 남는다. 기억하면 「입력」이 Nook 의 입력란에 값을 친다.
    func test_Nook_의_앱이_앞에_와도_그_전에_쓰던_앱을_지킨다() {
        XCTAssertEqual(nook.count, Module.all.count + 1)
        for id in nook { XCTAssertFalse(InputTarget.remembers(AppIdentity(pid: 300, bundleID: id), own: own, nookBundleIDs: nook), id) }
        XCTAssertFalse(InputTarget.remembers(own, own: own, nookBundleIDs: nook))
        XCTAssertFalse(InputTarget.remembers(nil, own: own, nookBundleIDs: nook))
    }

    // MARK: 「입력」 뒤 앞 앱 대조

    // 상황: 「입력」을 눌러 Nook 윈도우가 내려가고 기억한 앱이 다시 앞에 왔다.
    // 기대: 타이핑한다.
    func test_기억한_앱이_그대로_앞이면_타이핑한다() {
        XCTAssertEqual(InputDecision.decide(remembered: browser, current: browser, own: own), .type)
        XCTAssertNil(InputDecision.type.notice())
    }

    // 상황: Nook 윈도우가 내려간 뒤 메신저가 앞에 있다.
    // 기대: 타이핑하지 않고 사유를 알린다. 치면 암호가 대화창에 들어가고, 알리지 않으면 사람은 왜 안 됐는지 모른다.
    func test_앞_앱이_바뀌었으면_입력하지_않고_알린다() {
        let messenger = AppIdentity(pid: 300, bundleID: "com.example.messenger")
        let decision = InputDecision.decide(remembered: browser, current: messenger, own: own)
        XCTAssertEqual(decision, .frontAppChanged)
        XCTAssertEqual(decision.notice()?.title, "입력하지 않았습니다.")
        XCTAssertEqual(InputDecision.decide(remembered: browser, current: own, own: own), .frontAppChanged)
    }

    // 상황: 입력할 앱을 기억하지 않은 채 「입력」에 닿았다.
    // 기대: 타이핑하지 않고, 입력란에 커서를 둔 뒤 「입력」만 다시 누르라고 알린다. 윈도우를 다시 열 필요는 없다.
    func test_기억한_앱이_없으면_입력하지_않고_알린다() throws {
        let decision = InputDecision.decide(remembered: nil, current: browser, own: own)
        XCTAssertEqual(decision, .noTarget)
        XCTAssertTrue(decision.notice()?.detail.contains("커서를 둔 뒤 「입력」을 다시") == true)
        for stopped in [InputDecision.noTarget, .frontAppChanged, .focusStuck] {
            XCTAssertFalse(try XCTUnwrap(stopped.notice()).detail.contains("단축키"))
            XCTAssertFalse(try XCTUnwrap(stopped.notice()).detail.contains("⌃⌥⌘L"))
        }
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

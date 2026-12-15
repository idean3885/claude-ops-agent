import XCTest
@testable import NookCore

/// 화면 뒤의 판정 (#1485). 삭제 버튼 자리 · 남은 시간 · ⌘Z 범위 · 정리 시점 · 편집 화면 열기 · 위임 쓰기 · 참조 문구.
/// 실패 메시지에 값을 싣지 않는다: 문구 검사는 contains 로만 보고 문구 전체를 비교 출력하지 않는다.
final class ScreenStateTests: XCTestCase {
    private let clock = TestClock()

    // MARK: 삭제 · 복구 (ADR-0053 「흐름」 삭제 · 복구)

    // 상황: 사람이 목록 줄의 「삭제」를 누르고, 습관대로 같은 자리를 한 번 더 누른다.
    // 기대: 첫 클릭 뒤 그 자리는 「복구」가 되고, 두 번째 클릭은 복구라 다시 「삭제」로 돌아온다.
    // 두 번째 클릭이 삭제 확정이면 실수 삭제를 되돌릴 길이 없다.
    func test_삭제를_누른_자리는_복구가_되고_다시_누르면_삭제로_돌아온다() throws {
        let draft = try webItem()
        var contents = try vaultContents(draft)
        let id = draft.item.id
        XCTAssertEqual(slot(id, contents), .delete)

        contents.delete(id: id, at: clock.now)
        XCTAssertEqual(slot(id, contents), .restore(minutesLeft: 10))
        XCTAssertEqual(slot(id, contents).buttonTitle, "복구")

        try contents.restore(id: id, at: clock.now)
        XCTAssertEqual(slot(id, contents), .delete)
        XCTAssertEqual(slot(id, contents).buttonTitle, "삭제")
    }

    // 상황: 삭제 예정 항목이 목록에 흐리게 남아 남은 시간을 보인다.
    // 기대: 분은 올림이다. 9분 1초 남으면 10분, 30초 남으면 1분, 다 지나면 「곧 지움」. 내림이면 남은 시간이 있는데 0분으로 보인다.
    func test_남은_시간은_분_단위로_올림한다() throws {
        let draft = try webItem()
        var contents = try vaultContents(draft)
        contents.delete(id: draft.item.id, at: clock.now)
        let row = { ItemListRow.rows(contents, at: self.clock.now).first { $0.id == draft.item.id } }

        XCTAssertEqual(row()?.remainingText, "삭제 예정 · 10분 남음")
        clock.advance(59)
        XCTAssertEqual(row()?.remainingText, "삭제 예정 · 10분 남음")
        clock.advance(9 * 60 - 29)
        XCTAssertEqual(row()?.remainingText, "삭제 예정 · 1분 남음")
        clock.advance(30)
        XCTAssertEqual(row()?.remainingText, "삭제 예정 · 곧 지움")
        XCTAssertEqual(row()?.isPendingDeletion, true)
    }

    // 상황: 팝오버 목록에서 항목 A 를, 설정의 목록에서 그 뒤에 항목 B 를 지운다. 팝오버에서 ⌘Z 를 두 번 누른다.
    // 기대: 팝오버의 ⌘Z 는 A 만 되살리고, 더 최근인 B(다른 목록에서 지움)는 건드리지 않는다. B 는 설정의 ⌘Z 로 돌아온다.
    // 포커스 밖 목록의 항목이 되살아나면 사람이 보지 않은 곳에서 항목이 돌아온다.
    func test_Command_Z_는_포커스된_목록에서_지운_항목만_되살린다() throws {
        let first = try webItem(name: "A")
        let second = try webItem(name: "B")
        var contents = try vaultContents(first, second)
        var popover = DeletionScope()
        var settings = DeletionScope()

        contents.delete(id: first.item.id, at: clock.now)
        popover.noteDeleted(first.item.id)
        clock.advance(60)
        contents.delete(id: second.item.id, at: clock.now)
        settings.noteDeleted(second.item.id)

        XCTAssertEqual(popover.undo(in: &contents, at: clock.now)?.id, first.item.id)
        XCTAssertNil(popover.undo(in: &contents, at: clock.now), "다른 목록에서 지운 항목은 되살리지 않는다")
        XCTAssertNotNil(contents.item(id: second.item.id)?.deletedAt)
        XCTAssertEqual(settings.undo(in: &contents, at: clock.now)?.id, second.item.id)
    }

    // 상황: 한 목록에서 둘을 차례로 지운 뒤, 다른 항목의 값을 바꿔 저장하고 ⌘Z 를 누른다.
    // 기대: 최근에 지운 것부터 하나씩 되살리고, 값 변경은 되돌리지 않는다. 값 변경 · 회전은 ⌘Z 대상이 아니다.
    func test_Command_Z_는_최근에_지운_것부터_하나씩_되살리고_값_변경은_되돌리지_않는다() throws {
        let first = try webItem(name: "A")
        let second = try webItem(name: "B")
        let kept = try webItem(name: "C", password: fixtureValue(3))
        var contents = try vaultContents(first, second, kept)
        var scope = DeletionScope()
        contents.delete(id: first.item.id, at: clock.now)
        scope.noteDeleted(first.item.id)
        clock.advance(10)
        contents.delete(id: second.item.id, at: clock.now)
        scope.noteDeleted(second.item.id)

        var form = RegisterForm.replacing(kept.item, in: contents)
        form.fields[1].value = fixtureValue(4)
        try contents.save(try form.build())

        XCTAssertEqual(scope.undo(in: &contents, at: clock.now)?.id, second.item.id)
        XCTAssertEqual(scope.undo(in: &contents, at: clock.now)?.id, first.item.id)
        XCTAssertNil(scope.undo(in: &contents, at: clock.now))
        XCTAssertTrue(contents.text(contents.item(id: kept.item.id), "암호") == fixtureValue(4), "값 변경이 되돌려졌다")
    }

    // MARK: 정리 시점

    // 상황: 앱이 꺼진 사이 10분이 지난 삭제 예정 항목이 있다. 앱이 켜지고(금고는 잠김), 주기 점검이 돌고, 사람이 처음 금고를 연다.
    // 기대: 켜질 때와 잠긴 동안의 점검은 정리하지 않는다(Touch ID 를 묻지 않는다). 첫 잠금 해제 때 바로 정리하고, 그 뒤 해제는 다시 부르지 않으며
    // 열린 동안의 점검은 정리한다. 켜질 때 정리하려고 Touch ID 를 물으면 사람이 시키지 않은 확인 창이 뜬다.
    func test_정리는_앱_시작_뒤_첫_잠금_해제_때_하고_잠긴_동안은_하지_않는다() throws {
        let draft = try webItem()
        var contents = try vaultContents(draft)
        contents.delete(id: draft.item.id, at: clock.now)
        clock.advance(VaultContents.deletionGrace + 60)
        var unlocked = false
        var purges = 0
        let purger = DeletionPurger(isUnlocked: { unlocked }, purge: {
            purges += 1
            contents.purge(at: self.clock.now)
        })

        purger.tick()
        XCTAssertEqual(purges, 0, "잠긴 동안 정리하지 않는다")
        XCTAssertTrue(contents.hasExpiredDeletions(at: clock.now))

        unlocked = true
        purger.vaultUnlocked()
        XCTAssertEqual(purges, 1)
        XCTAssertNil(contents.item(id: draft.item.id))
        XCTAssertFalse(contents.hasExpiredDeletions(at: clock.now))

        purger.vaultUnlocked()
        XCTAssertEqual(purges, 1, "첫 해제 뒤는 주기 점검이 맡는다")
        purger.tick()
        XCTAssertEqual(purges, 2)
    }

    // MARK: 편집 화면 열기

    // 상황: 조회 화면을 띄워 둔 사이 금고가 잠기고(15분 만료 · 화면 잠금), 사람이 「수정」을 누른다.
    // 기대: 잠겨 있으면 Touch ID 를 받은 뒤 열고, 열려 있으면 바로 연다. 보안 칩 키가 무효면 복구 코드가 먼저다.
    func test_금고가_잠긴_뒤에는_편집_화면을_열_때_Touch_ID_를_받는다() {
        XCTAssertEqual(EditorOpening.decide(.locked), .touchID)
        XCTAssertEqual(EditorOpening.decide(.unlocked(until: clock.now.addingTimeInterval(60))), .open)
        XCTAssertEqual(EditorOpening.decide(.needsRecovery), .recoveryNeeded)
    }

    // MARK: 위임

    // 상황: 사람이 API 항목의 「쓰기 (긴급, 30분 · Touch ID)」를 켜려다 Touch ID 를 거절한다. 다시 켜고 이번에는 확인한다.
    // 기대: 거절이면 쓰기는 꺼진 채 저장되고, 확인하면 확인한 시각부터 30분이 저장된다. 거절에도 켜지면 사람 확인 없이 쓰기가 열린다.
    func test_쓰기를_켤_때_Touch_ID_를_거절하면_꺼진_채다() throws {
        var form = apiForm()
        XCTAssertEqual(form.delegationTargets, [.api])
        XCTAssertFalse(form.requestWrite(for: .api, confirm: { false }, now: { self.clock.now }))
        XCTAssertNil(form.delegation(for: .api).writeMinutesLeft(at: clock.now))
        XCTAssertNil(try form.build().item.delegation(for: .api).writeUntil)

        clock.advance(5)
        XCTAssertTrue(form.requestWrite(for: .api, confirm: { true }, now: { self.clock.now }))
        let saved = try form.build().item.delegation(for: .api)
        XCTAssertEqual(saved.writeUntil, clock.now.addingTimeInterval(Delegation.writeWindow))
        XCTAssertEqual(saved.writeMinutesLeft(at: clock.now), 30)
    }

    // 상황: 사람이 어댑터 체크(「API 통신」)를 끈다.
    // 기대: 읽기와 켜 둔 쓰기가 함께 꺼진다. 체크를 껐는데 쓰기가 남으면 사람이 맡기지 않은 쓰기가 30분 동안 열려 있다.
    func test_어댑터_체크를_끄면_읽기와_쓰기가_함께_꺼진다() throws {
        var form = apiForm()
        form.requestWrite(for: .api, confirm: { true }, now: { self.clock.now })
        form.setDelegated(false, for: .api)
        XCTAssertFalse(form.isDelegated(.api, at: clock.now))
        XCTAssertEqual(try form.build().item.delegation(for: .api), Delegation(read: false, writeUntil: nil))
    }

    // MARK: 값 참조 (ADR-0053 「흐름」 값 참조)

    // 상황: 금고에 같은 암호를 쓰는 항목이 있고, 사람이 새 항목에 같은 값을 넣어 저장하려 한다.
    // 기대: 「참조로 바꿀까요」 후보가 나오고, 문구에는 필드 이름과 같은 값을 가리키는 「항목 › 필드」만 있고 값은 없다.
    // 문구에 값이 있으면 화면에 비밀이 나온다.
    func test_참조_후보_문구에는_항목_필드_경로만_있고_값이_없다() throws {
        let existing = try webItem(name: "기존", password: fixtureValue(5))
        let contents = try vaultContents(existing)
        var form = RegisterForm.new
        form.name = "새 항목"
        form.fields[0].name = "암호"
        form.fields[0].value = fixtureValue(5)
        let prompt = try XCTUnwrap(ReferencePrompt.make(try form.build(), in: contents))

        XCTAssertEqual(prompt.candidates.count, 1)
        XCTAssertEqual(prompt.candidates[0].usedBy, [existing.item.id])
        let shown = ([ReferencePrompt.message] + prompt.lines).joined(separator: "\n")
        XCTAssertFalse(shown.contains(fixtureValue(5)), "참조 후보 문구에 값이 있다")
        XCTAssertTrue(prompt.lines == ["필드 「암호」: 같은 값이 이미 있습니다: dev/기존 › 암호"], "같은 값 안내가 「항목 › 필드」가 아니다")
    }

    // 상황: 수정 화면을 열어 값을 건드리지 않고 메모만 고쳐 저장한다(금고에 같은 내용 값이 따로 있다).
    // 기대: 묻지 않는다. 이번에 넣지 않은 값까지 물으면 저장할 때마다 같은 질문이 뜬다.
    func test_그대로_둔_값은_참조로_바꿀지_묻지_않는다() throws {
        let first = try webItem(name: "A", password: fixtureValue(5))
        let second = try webItem(name: "B", password: fixtureValue(5))
        let contents = try vaultContents(first, second)
        var form = RegisterForm.replacing(second.item, in: contents)
        form.memo = "메모"
        XCTAssertNil(ReferencePrompt.make(try form.build(), in: contents))
    }

    // 상황: 사람이 「도구」 항목에서 「참조 추가…」로 「원래 › 암호」를 골라 저장한 뒤, 원래 항목의 편집 화면에서 그 값을 바꾼다.
    // 기대: 값을 복사하지 않고 같은 값을 가리켜, 바꾼 값이 두 항목에 함께 반영된다. 바꾸는 쪽 화면은 함께 바뀌는 곳을
    // 「항목 › 필드」로 알린다(값은 없다). 알리지 않으면 사람이 모르는 사이 다른 항목의 로그인이 바뀐다.
    func test_참조를_추가한_값을_바꾸면_두_항목에_반영되고_함께_바뀌는_곳을_알린다() throws {
        let source = try webItem(name: "원래", password: fixtureValue(6))
        var contents = try vaultContents(source, toolItem(bundleID: "com.example.tool", name: "도구"))
        let tool = try XCTUnwrap(contents.visibleItems.first { $0.name == "도구" })
        var board = ReferenceBoard(itemID: tool.id)
        board.selectItem(source.item.id)
        board.selectField(try XCTUnwrap(contents.referenceFields(of: source.item.id, for: tool.id).first { $0.name == "암호" }),
                          in: tool)
        try contents.addReference(try XCTUnwrap(board.addition()))
        let shared = source.item.fields[1].valueID
        XCTAssertEqual(contents.usages(ofValue: shared).count, 2)

        var editing = RegisterForm.replacing(source.item, in: contents)
        XCTAssertEqual(editing.sharedPlaces(at: 1), ["dev/도구 › 암호"])
        XCTAssertNil(editing.sharedChangeNotice(at: 1), "바꾸기 전에는 알리지 않는다")
        editing.fields[1].value = fixtureValue(7)
        let notice = try XCTUnwrap(editing.sharedChangeNotice(at: 1))
        XCTAssertTrue(notice == "저장하면 함께 바뀝니다: dev/도구 › 암호", "함께 바뀌는 곳이 「항목 › 필드」가 아니다")
        try contents.save(try editing.build())
        XCTAssertTrue(contents.text(contents.item(id: tool.id), "암호") == fixtureValue(7), "참조한 항목에 새 값이 반영되지 않았다")
    }

    // MARK: 편집 화면 입력

    // 상황: 사람이 필드 줄을 아래로 옮기고 저장한다(수정으로 연 비밀 필드는 비워 둔 채).
    // 기대: 필드 순서가 바뀌고 각 필드는 원래 값을 그대로 가리킨다. 줄만 옮기고 값이 따라오지 않으면 다른 필드의 값을 타이핑한다.
    func test_필드_줄을_옮기면_순서만_바뀌고_값은_그_필드를_따라간다() throws {
        let draft = try webItem(password: fixtureValue(8))
        var contents = try vaultContents(draft)
        var form = RegisterForm.replacing(draft.item, in: contents)
        form.moveField(at: 0, by: 1)
        XCTAssertTrue(form.keepsStoredValue(at: 0))
        try contents.save(try form.build())
        let saved = try XCTUnwrap(contents.item(id: draft.item.id))
        XCTAssertEqual(saved.fields.map(\.name), ["암호", "아이디"])
        XCTAssertTrue(contents.text(saved, "암호") == fixtureValue(8), "옮긴 필드의 값이 바뀌었다")
        XCTAssertEqual(saved.inputOrder, draft.item.inputOrder)
    }

    // 상황: 사람이 API 항목에 인증 방식(기본 주소 · 자리)을 넣는다. 그대로 다시 열면 바뀐 것이 없다.
    // 기대: 처음 넣을 때는 저장 전 확인(Touch ID) 대상이고, 저장된 것과 같으면 아니다. 확인 문구에는 값이 없다.
    func test_인증_방식을_새로_넣거나_바꾸면_저장_전에_확인한다() throws {
        let api = try apiDraft()
        var contents = try vaultContents(api)
        var form = RegisterForm.replacing(api.item, in: contents)
        XCTAssertFalse(form.authSchemeChanged)
        form.authSchemeDraft = AuthSchemeDraft(baseURL: " https://api.example.com ",
                                               placements: [.init(purpose: .appKey, location: .header, name: "X-App-Key", prefix: "Key ")])
        XCTAssertTrue(form.authSchemeChanged)
        let draft = try form.build()
        let scheme = try XCTUnwrap(draft.item.authScheme)
        XCTAssertEqual(scheme.baseURL, "https://api.example.com")
        let reason = AuthSchemePrompt.reason(item: draft.item.reference, scheme: scheme)
        XCTAssertTrue(reason.hasPrefix("이 인증 방식을 저장할까요"))
        XCTAssertFalse(reason.contains(fixtureValue(1)), "확인 문구에 값이 있다")

        try contents.save(draft)
        let reopened = RegisterForm.replacing(draft.item, in: contents)
        XCTAssertFalse(reopened.authSchemeChanged)
    }

    // 상황: 사람이 터널의 SSH 항목만 고르고 포트를 비워 저장한다 · 다 비운다.
    // 기대: 포트가 형식 밖이면 저장하지 않고, 다 비우면 터널 없음이다.
    func test_터널은_SSH_항목과_원격_주소_포트를_다_채워야_저장된다() throws {
        var form = apiForm()
        form.tunnel = TunnelDraft(viaItemID: UUID(), remoteHost: "10.0.0.5", remotePort: "")
        XCTAssertThrowsError(try form.build()) { XCTAssertEqual($0 as? VaultItem.Rejection, .invalidTunnel) }
        form.tunnel?.remotePort = "8080"
        XCTAssertEqual(try form.build().item.tunnel?.remotePort, 8080)
        form.tunnel = TunnelDraft()
        XCTAssertNil(try form.build().item.tunnel)
    }

    // MARK: 조회 화면

    // 상황: 두 항목이 쓰는 값을 가진 항목을 연다.
    // 기대: 조회 화면에는 필드 이름 · 용도와 함께 바뀌는 곳(「항목 › 필드」)이 보이고 값 내용은 어디에도 없다.
    func test_조회_화면은_값을_가리고_참조와_위임_상태를_보인다() throws {
        let first = try webItem(name: "A", password: fixtureValue(9))
        var contents = try vaultContents(first)
        var shared = ItemDraft(item: VaultItem(environment: "dev", name: "B", destination: .none, fields: [], inputOrder: []))
        shared.addReference("암호", purpose: .password, valueID: try XCTUnwrap(first.item.field(named: "암호")).valueID)
        try contents.save(shared)
        let overview = ItemOverview.make(first.item, in: contents, at: clock.now)

        XCTAssertEqual(overview.fields.map(\.name), ["아이디", "암호"])
        XCTAssertEqual(overview.fields.map(\.reference), [nil, "함께 바뀌는 곳: dev/B › 암호"])
        XCTAssertEqual(overview.authScheme, "인증 방식 없음")
        let shown = ([overview.title, overview.kind, overview.adapter, overview.authScheme] + overview.delegations
                     + overview.fields.flatMap { [$0.name, $0.purpose, $0.reference ?? ""] }).joined(separator: "\n")
        XCTAssertFalse(shown.contains(fixtureValue(9)) || shown.contains("dummy-user"), "조회 화면 문구에 값이 있다")

        let api = try apiDraft()
        let apiOverview = ItemOverview.make(api.item, in: try vaultContents(api), at: clock.now)
        XCTAssertEqual(apiOverview.delegations, ["API 통신: 읽기 켬 · 쓰기 꺼짐"])
    }

    // MARK: 팝오버 · 알림

    // 상황: 팝오버를 연다.
    // 기대: 사용 안내 한 줄에 앱이 등록한 단축키와 입력 길(항목 줄 「입력」)이 들어간다 (#1507).
    func test_사용_안내는_등록한_단축키를_넣는다() {
        let key = HotKeyLabel.text(control: true, option: true, shift: false, command: true, key: "L")
        XCTAssertEqual(key, "⌃⌥⌘L")
        XCTAssertEqual(UsageGuide.text(hotKey: key), "입력란에 커서 → ⌃⌥⌘L → 항목 줄 「입력」")
    }

    // 상황: 에이전트 줄에 조치 안내를 붙일지 정한다.
    // 기대: 할 일이 없으면 없고, 다시 확인할 어댑터가 있으면 설정의 어댑터로, 알림이 꺼져 있으면 에이전트로 보낸다.
    func test_조치가_필요할_때만_설정으로_가는_안내_줄을_붙인다() {
        XCTAssertNil(AgentAttention.evaluate(notificationsAllowed: true, reconfirm: []))
        XCTAssertNil(AgentAttention.evaluate(notificationsAllowed: nil, reconfirm: []))
        XCTAssertEqual(AgentAttention.evaluate(notificationsAllowed: false, reconfirm: [])?.section, .agent)
        XCTAssertEqual(AgentAttention.evaluate(notificationsAllowed: false, reconfirm: ["배포 도구"]),
                       .adapterNeedsReconfirmation("배포 도구"))
        XCTAssertEqual(AgentAttention.adapterNeedsReconfirmation("배포 도구").section, .adapter)
    }

    // 상황: 어댑터가 사람만 할 수 있는 사전 조건 실패(네트워크 등)를 여러 줄 사유로 알린다.
    // 기대: 알림 제목은 어댑터 이름과 항목, 본문은 사유 첫 줄이다.
    func test_사전_조건_실패_알림은_어댑터_이름과_사유_첫_줄이다() {
        let name = AgentNotice.adapterName(command: "ssh exec")
        XCTAssertEqual(name, "SSH")
        let notice = AgentNotice.precondition(adapterName: name, item: "dev/bastion", reason: "VPN 연결 필요\n자세한 출력")
        XCTAssertEqual(notice.title, "SSH 사전 조건 실패 · dev/bastion")
        XCTAssertEqual(notice.body, "VPN 연결 필요")
        XCTAssertEqual(AgentNotice.adapterName(command: "deploy-tool run"), "deploy-tool")
    }

    // MARK: 도우미

    private func slot(_ id: UUID, _ contents: VaultContents) -> DeleteSlot {
        DeleteSlot.of(contents.item(id: id)!, at: clock.now)
    }

    private func apiDraft() throws -> ItemDraft {
        var draft = ItemDraft(item: VaultItem(environment: "dev", name: "api", destination: .none, fields: [], inputOrder: []))
        draft.addText("앱키", fixtureValue(1), purpose: .appKey)
        draft.addText("시크릿", fixtureValue(2), purpose: .secret)
        return draft
    }

    private func apiForm() -> RegisterForm {
        let draft = try! apiDraft()
        return RegisterForm.replacing(draft.item, in: try! vaultContents(draft))
    }
}

/// 같은 항목의 편집 화면과 참조 추가 윈도우를 함께 열지 않는다 (#1507).
final class SameItemWindowsTests: XCTestCase {
    // 상황: 항목 A 의 편집 화면이 열려 있다. A 와 B 의 참조 추가를 연다.
    // 기대: A 는 겹침으로 막고 B 는 연다. 막지 않으면 편집 저장이 참조 추가로 더한 필드를 조용히 지운다.
    func test_같은_항목을_고치는_윈도우가_열려_있으면_새로_열지_않는다() {
        let a = UUID(), b = UUID()
        XCTAssertTrue(SameItemWindows.conflicts(open: a, requested: a))
        XCTAssertFalse(SameItemWindows.conflicts(open: a, requested: b))
        XCTAssertFalse(SameItemWindows.conflicts(open: nil, requested: a), "닫혀 있거나 새 항목 편집이면 막지 않는다")
    }
}

import XCTest
@testable import NookCore

/// 값과 참조 (ADR-0053 「도메인」 값 · 참조, docs/design/secrets.md 「흐름」 값 참조, ADR-0053 「결정과 근거」 필드는 늘 값을 참조한다, #1485).
final class ValueReferenceTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-values-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// 같은 암호를 쓰고 계정명은 서비스마다 다른 두 웹 항목. 둘째 항목의 암호 칸은 첫째 항목의 암호 값을 참조한다.
    private func sharedPasswordItems() throws -> (first: ItemDraft, second: ItemDraft) {
        let first = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        var second = ItemDraft(item: VaultItem(environment: "dev", name: "B", destination: .web(host: try HostName(normalizing: "b.example.com")),
                                               fields: [], inputOrder: WebDefaults.inputOrder))
        second.addText("아이디", "other-user", isSecret: false, purpose: .account)
        second.addReference("암호", purpose: .password, valueID: first.item.fields[1].valueID)
        return (first, second)
    }

    // 상황: 두 서비스가 같은 암호를 참조한다. 사람이 A 의 수정 화면에서 암호를 회전해 저장한다(금고 파일까지 거친다).
    // 기대: A · B 모두 새 값을 타이핑하고, 이전 값은 금고에 남지 않는다. B 가 옛 값을 쓰면 회전이 어긋나 B 로그인이 막힌다.
    func test_값을_회전하면_그_값을_참조한_두_항목이_모두_새_값을_쓴다() throws {
        let (first, second) = try sharedPasswordItems()
        let vault = try setUpVault(at: directory.appendingPathComponent("vault.nook"))
        try vault.update { contents in
            try contents.save(first)
            try contents.save(second)
        }
        let opened = try vault.load()
        var form = RegisterForm.replacing(first.item, in: opened)
        form.fillGenerated(fixtureValue(2), at: 1)
        try vault.update { try $0.save(try form.build()) }

        let contents = try vault.load()
        XCTAssertEqual(try contents.typingSteps(for: first.item), [.text("dummy-user"), .tab, .text(fixtureValue(2))])
        XCTAssertEqual(try contents.typingSteps(for: second.item), [.text("other-user"), .tab, .text(fixtureValue(2))])
        XCTAssertFalse(contents.values.contains { $0.value == fixtureValue(1) }, "이전 값은 남기지 않는다")
        XCTAssertEqual(contents.values.count, 3)
    }

    // 상황: B 의 수정 화면을 열어 둔 사이 A 에서 공유 암호를 회전했다. B 화면에서는 아이디만 고쳐 저장한다.
    // 기대: 공유 암호는 새 값 그대로다. 열 때 읽은 옛 값으로 덮으면 회전이 되돌려져 A 로그인이 막힌다.
    func test_다른_칸만_고쳐_저장하면_열어_둔_사이_회전한_값을_옛_값으로_덮지_않는다() throws {
        let (first, second) = try sharedPasswordItems()
        var contents = try vaultContents(first, second)
        var staleForm = RegisterForm.replacing(second.item, in: contents)

        var rotate = RegisterForm.replacing(first.item, in: contents)
        rotate.fillGenerated(fixtureValue(2), at: 1)
        try contents.save(try rotate.build())

        staleForm.fields[0].value = "renamed-user"
        try contents.save(try staleForm.build())
        XCTAssertEqual(try contents.typingSteps(for: first.item).last, .text(fixtureValue(2)))
        XCTAssertEqual(try contents.typingSteps(for: second.item), [.text("renamed-user"), .tab, .text(fixtureValue(2))])
    }

    // 상황: 두 항목이 쓰는 값을 사람이 지우려 한다.
    // 기대: 쓰는 곳(두 항목)을 보이고 지우지 않는다. 지우면 두 항목이 가리킬 값을 잃어 로그인 · 실행이 모두 깨진다.
    // 쓰는 곳이 모두 없어진 값은 저장 · 삭제 확정 때 금고에서 빠진다.
    func test_쓰는_곳이_남은_값은_지우지_않고_쓰는_곳을_보인다() throws {
        let (first, second) = try sharedPasswordItems()
        var contents = try vaultContents(first, second)
        let shared = first.item.fields[1].valueID
        XCTAssertEqual(Set(contents.usages(ofValue: shared).map(\.id)), [first.item.id, second.item.id])

        XCTAssertThrowsError(try contents.deleteValue(id: shared)) { error in
            guard case .inUse(let users)? = error as? VaultContents.ValueRejection else { return XCTFail("\(error)") }
            XCTAssertEqual(Set(users), [first.item.id, second.item.id])
        }
        XCTAssertNotNil(contents.value(id: shared))

        // B 가 자기 값을 갖게 되면 쓰는 곳은 A 하나다. 그래도 지우지 않는다.
        var own = second
        own.item.fields[1].valueID = UUID()
        own.values = [VaultValue.text(fixtureValue(3), isSecret: true, name: "B 암호", id: own.item.fields[1].valueID)]
        try contents.save(own)
        XCTAssertEqual(contents.usages(ofValue: shared).map(\.id), [first.item.id])
        XCTAssertThrowsError(try contents.deleteValue(id: shared))

        // A 가 삭제 확정되면 쓰는 곳이 없어진 값은 금고에서 빠진다.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        contents.delete(id: first.item.id, at: now)
        XCTAssertNotNil(contents.value(id: shared), "삭제 예정인 동안에는 복구할 수 있어 값을 남긴다")
        contents.purge(at: now.addingTimeInterval(VaultContents.deletionGrace))
        XCTAssertNil(contents.value(id: shared))
        XCTAssertThrowsError(try contents.deleteValue(id: shared)) {
            XCTAssertEqual($0 as? VaultContents.ValueRejection, .unknownValue)
        }
    }

    // 상황: 수정에서 칸을 지우고 저장한다. 기대: 그 칸만 쓰던 값은 금고에서 빠진다. 남으면 지운 값이 금고 · 백업에 계속 실린다.
    func test_참조가_없어진_값은_저장할_때_금고에서_빠진다() throws {
        let draft = try webItem(password: fixtureValue(1))
        var contents = try vaultContents(draft)
        var form = RegisterForm.replacing(draft.item, in: contents)
        form.removeField(at: 1)
        try contents.save(try form.build())
        XCTAssertEqual(contents.values.map(\.value), ["dummy-user"])
    }

    // 상황: 칸이 금고에 없는 값을 가리키거나, 파일 키 용도의 칸이 텍스트 값을(그 반대도) 가리킨 채 저장한다.
    // 기대: 저장하지 않고 금고는 그대로다. 저장되면 타이핑 · 실행 때 값을 찾지 못하거나 PEM 을 타이핑하는 길이 생긴다.
    func test_없는_값이나_용도와_종류가_어긋난_값을_가리키면_저장하지_않는다() throws {
        let before = try vaultContents(try webItem())
        var contents = before

        var dangling = ItemDraft(item: VaultItem(environment: "", name: "x", destination: .none, fields: [], inputOrder: []))
        dangling.addReference("암호", purpose: .password, valueID: UUID())
        XCTAssertThrowsError(try contents.save(dangling)) { XCTAssertEqual($0 as? VaultItem.Rejection, .missingValue) }

        var textAsFile = ItemDraft(item: VaultItem(environment: "", name: "y", destination: .none, fields: [], inputOrder: []))
        textAsFile.addField("KEY", purpose: .fileKey, value: .text(fixtureValue(5), isSecret: true))
        XCTAssertThrowsError(try contents.save(textAsFile)) { XCTAssertEqual($0 as? VaultItem.Rejection, .purposeKindMismatch) }

        var fileAsText = ItemDraft(item: VaultItem(environment: "", name: "z", destination: .none, fields: [], inputOrder: []))
        fileAsText.addField("암호", purpose: .password, value: .file(contents: dummyKeyFile(), fileName: "k.pem"))
        XCTAssertThrowsError(try contents.save(fileAsText)) { XCTAssertEqual($0 as? VaultItem.Rejection, .purposeKindMismatch) }

        XCTAssertEqual(contents, before)
    }

    // MARK: 이미 있는 값을 넣은 편집 저장 (#1512)

    /// 확인을 물으면 실패하는 편집 저장. 가리키게 된 기존 값의 경로를 돌려준다.
    private func saveUnasked(_ draft: ItemDraft, in contents: inout VaultContents) throws -> [String] {
        try XCTUnwrap(try contents.saveReferencingExisting(draft, confirm: { _ in XCTFail("확인을 물었다"); return false }))
    }

    private func blank(_ name: String) -> ItemDraft {
        ItemDraft(item: VaultItem(environment: "dev", name: name, destination: .none, fields: [], inputOrder: []))
    }

    // 상황: 새 항목에 넣은 암호가 금고의 다른 항목 암호와 같다. 수정 화면에서 기존 암호를 그 값으로 바꿔도 같다.
    // 기대: 묻지 않고 기존 값을 가리키고, 그 값의 「항목 › 필드」를 돌려준다. 같은 내용의 값이 둘이면 다음 회전부터 어긋난다.
    func test_다른_항목과_같은_값을_저장하면_묻지_않고_그_값을_참조한다() throws {
        let existing = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        let edited = try webItem("c.example.com", name: "C", password: fixtureValue(2))
        var contents = try vaultContents(existing, edited)
        let shared = existing.item.fields[1].valueID

        var new = blank("B")
        new.addText("암호", fixtureValue(1))
        XCTAssertEqual(try saveUnasked(new, in: &contents), ["dev/A › 암호"])
        XCTAssertEqual(contents.item(id: new.item.id)?.fields.map(\.valueID), [shared])

        var form = RegisterForm.replacing(edited.item, in: contents)
        form.fields[1].value = fixtureValue(1)
        XCTAssertEqual(try saveUnasked(try form.build(), in: &contents), ["dev/A › 암호"])
        XCTAssertEqual(contents.item(id: edited.item.id)?.fields[1].valueID, shared)
        XCTAssertNil(contents.value(id: edited.item.fields[1].valueID), "같은 내용의 값이 남았다")
    }

    // 상황: A · B 가 함께 쓰는 암호를 A 의 수정 화면에서 C 의 암호와 같은 값으로 바꾼다.
    // 기대: A · B 모두 C 의 값을 가리킨다. A 만 옮기면 B 에 같은 내용의 값이 따로 남아 다음 회전에서 B 의 로그인이 막힌다.
    func test_함께_쓰던_값을_바꾸면_함께_쓰던_필드가_모두_옮겨_간다() throws {
        let first = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        var second = blank("B")
        second.addReference("pw", purpose: .password, valueID: first.item.fields[1].valueID)
        let third = try webItem("c.example.com", name: "C", password: fixtureValue(2))
        var contents = try vaultContents(first, second, third)

        var form = RegisterForm.replacing(first.item, in: contents)
        form.fields[1].value = fixtureValue(2)
        XCTAssertEqual(try saveUnasked(try form.build(), in: &contents), ["dev/C › 암호"])
        XCTAssertEqual(Set(contents.usages(ofValue: third.item.fields[1].valueID).map(\.name)), ["A", "B", "C"])
        XCTAssertNil(contents.value(id: first.item.fields[1].valueID))
    }

    // 상황: 계정과 암호가 같은 값인 항목을 저장한다. 다른 항목에 그 값이 있을 때도 저장한다.
    // 기대: 한 항목의 두 필드는 같은 값을 가리키지 않는다. 묶이면 암호만 바꿔도 계정이 함께 바뀐다.
    func test_한_항목의_두_필드는_내용이_같아도_합치지_않는다() throws {
        var draft = blank("A")
        draft.addText("계정", fixtureValue(1))
        draft.addText("암호", fixtureValue(1))
        var contents = VaultContents()
        XCTAssertEqual(try saveUnasked(draft, in: &contents), [])
        XCTAssertEqual(contents.values.count, 2)

        var other = blank("B")
        other.addText("계정", fixtureValue(1))
        other.addText("암호", fixtureValue(1))
        _ = try saveUnasked(other, in: &contents)
        let fields = try XCTUnwrap(contents.item(id: other.item.id)).fields
        XCTAssertNotEqual(fields[0].valueID, fields[1].valueID)
    }

    // 상황: 금고에 빈 값 · 비밀이 아닌 값 · 종류가 다른 값 · 삭제 예정 항목만 쓰는 값이 있고, 같은 내용을 새 항목에 넣어 저장한다.
    // 기대: 모두 따로 둔다. 빈 값을 묶으면 한쪽을 채울 때 다른 항목도 채워지고, 비밀이 아닌 값을 가리키면 비밀이 화면에 보이며,
    // 삭제 예정 항목은 목록에 없어 사람이 안내를 확인할 수 없다.
    func test_빈_값과_비밀이_아닌_값과_종류가_다른_값은_참조하지_않는다() throws {
        var existing = blank("A")
        existing.addText("빈 값", "")
        existing.addText("공개", fixtureValue(1), isSecret: false)
        existing.addFile("KEY", contents: Data(fixtureValue(2).utf8), fileName: "k.pem")
        var gone = blank("지운 항목")
        gone.addText("암호", fixtureValue(3))
        var contents = try vaultContents(existing, gone)
        contents.delete(id: gone.item.id, at: Date(timeIntervalSince1970: 1_800_000_000))
        let valueCount = contents.values.count

        var draft = blank("B")
        draft.addText("빈 값", "")
        draft.addText("비밀", fixtureValue(1))
        draft.addText("글자", Data(fixtureValue(2).utf8).base64EncodedString())
        draft.addText("암호", fixtureValue(3))
        XCTAssertEqual(try saveUnasked(draft, in: &contents), [])
        XCTAssertEqual(contents.values.count, valueCount + 4)
    }

    // 상황: 회전 보류(대상에서 이미 바꿨을 수 있는 새 값)가 남은 암호를 다른 항목과 같은 값으로 바꿔 저장한다.
    // 기대: 옮기지 않고 보류가 남는다. 값을 옮기면 보류도 지워져 대상의 새 값을 잃는다.
    func test_회전_보류가_남은_값은_옮기지_않는다() throws {
        let first = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        let second = try webItem("b.example.com", name: "B", password: fixtureValue(2))
        var contents = try vaultContents(first, second)
        let proposed = PendingSecret(valueID: first.item.fields[1].valueID, value: fixtureValue(3))
        contents.pending = [proposed]

        var draft = ItemDraft(item: first.item)
        draft.values = [.text(fixtureValue(2), isSecret: true, name: "암호", id: proposed.valueID)]
        XCTAssertEqual(try saveUnasked(draft, in: &contents), [])
        XCTAssertEqual(contents.pending, [proposed])
    }
}

/// 용도와 항목 종류 (ADR-0053 「도메인」 용도, #1485 「항목 모델」).
final class PurposeTests: XCTestCase {
    // 항목 종류는 저장하지 않고 용도로 정한다. 파일 키가 있으면 SSH, 앱키 · 시크릿이 있으면 API, 계정 · 암호면 로그인이다.
    // 종류가 어긋나면 어댑터 · 위임 화면이 엉뚱한 선택지를 보인다.
    func test_항목_종류는_필드_용도로_정한다() {
        func kind(_ purposes: [Purpose]) -> CredentialKind {
            VaultItem(environment: "", name: "x", destination: .none,
                      fields: purposes.enumerated().map { .init(name: "f\($0.offset)", purpose: $0.element, valueID: UUID()) },
                      inputOrder: []).credentialKind
        }
        XCTAssertEqual(kind([.account, .fileKey]), .ssh)
        XCTAssertEqual(kind([.appKey, .secret, .address]), .api)
        XCTAssertEqual(kind([.secret, .fileKey]), .ssh)
        XCTAssertEqual(kind([.account, .password]), .login)
        XCTAssertEqual(kind([.password]), .login)
        XCTAssertEqual(kind([.address, .general]), .general)
    }

    // 용도를 정하지 않은 칸은 보수적으로 고른다: 파일 → 파일 키, 비밀 → 암호, 웹 기본 아이디 칸 → 계정, 그 밖 → 일반.
    // 앱키 · 시크릿을 이름으로 짐작하면 인증 방식이 엉뚱한 값을 대상에 넣는다.
    func test_정하지_않은_용도는_종류와_비밀_여부로_보수적으로_고른다() {
        XCTAssertEqual(Purpose.inferred(kind: .file, isSecret: true, name: "KEY"), .fileKey)
        XCTAssertEqual(Purpose.inferred(kind: .text, isSecret: true, name: "api-secret"), .password)
        XCTAssertEqual(Purpose.inferred(kind: .text, isSecret: false, name: "아이디"), .account)
        XCTAssertEqual(Purpose.inferred(kind: .text, isSecret: false, name: "region"), .general)
    }
}

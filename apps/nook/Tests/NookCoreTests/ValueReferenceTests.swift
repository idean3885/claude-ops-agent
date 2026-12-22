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

    // MARK: 같은 내용의 값은 연결하지 않는다 (#1552)

    /// 확인을 물으면 실패하는 편집 저장.
    private func saveUnasked(_ draft: ItemDraft, in contents: inout VaultContents) throws {
        XCTAssertTrue(try contents.saveConfirmingLastReference(draft, confirm: { _ in XCTFail("확인을 물었다"); return false }))
    }

    private func blank(_ name: String) -> ItemDraft {
        ItemDraft(item: VaultItem(environment: "dev", name: name, destination: .none, fields: [], inputOrder: []))
    }

    // 상황: 새 항목 · 수정 화면에 금고의 다른 항목과 같은 내용을 넣어 저장한다. 다른 항목과 함께 쓰던 값을 같은 내용으로 바꿔도 같다.
    // 기대: 각자 따로 값을 둔다. 내용이 같을 뿐인데 묶이면, 한쪽을 바꿀 때 사람이 모르는 다른 항목까지 바뀐다.
    // 함께 쓰던 값은 함께 쓰는 그대로 바뀐다. 연결은 사람이 「참조 추가」로 만든 것뿐이다.
    func test_다른_항목과_같은_내용을_저장해도_연결하지_않는다() throws {
        let existing = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        var shared = blank("B")
        shared.addReference("pw", purpose: .password, valueID: existing.item.fields[1].valueID)
        let edited = try webItem("c.example.com", name: "C", password: fixtureValue(2))
        var contents = try vaultContents(existing, shared, edited)
        let sharedID = existing.item.fields[1].valueID

        var new = blank("D")
        new.addText("암호", fixtureValue(1))
        try saveUnasked(new, in: &contents)
        XCTAssertNotEqual(contents.item(id: new.item.id)?.fields.first?.valueID, sharedID)
        XCTAssertEqual(Set(contents.usages(ofValue: sharedID).map(\.name)), ["A", "B"])

        var form = RegisterForm.replacing(edited.item, in: contents)
        form.fields[1].value = fixtureValue(1)
        try saveUnasked(try form.build(), in: &contents)
        XCTAssertEqual(contents.item(id: edited.item.id)?.fields[1].valueID, edited.item.fields[1].valueID)

        var user = blank("E")
        user.addText("user", "dummy-user", isSecret: false)
        try saveUnasked(user, in: &contents)
        XCTAssertNotEqual(contents.item(id: user.item.id)?.fields.first?.valueID, existing.item.fields[0].valueID, "이름과 값이 같은 계정이 묶였다")

        var editing = RegisterForm.replacing(existing.item, in: contents)
        editing.fields[1].value = fixtureValue(2)
        try saveUnasked(try editing.build(), in: &contents)
        XCTAssertEqual(Set(contents.usages(ofValue: sharedID).map(\.name)), ["A", "B"], "함께 쓰던 값이 갈라졌다")
        XCTAssertTrue(contents.value(id: sharedID)?.value == fixtureValue(2), "함께 쓰는 값이 바뀌지 않았다")
    }

    // 상황: B 의 계정 · 암호가 A 의 값을 함께 쓴다. B 의 수정 화면에서 두 줄을 「연결 끊기」하고 암호만 새 값으로 바꿔 저장한다.
    // 기대: B 는 같은 내용(계정)과 바꾼 내용(암호)의 새 값을 갖고, A 는 원래 값을 그대로 쓴다. 묻는 것 없이 저장된다.
    // 떼지 못하면 이전 자동 연결로 묶인 필드를 지우고 다시 만들어야 한다.
    func test_연결_끊기는_이_필드만_같은_내용의_새_값으로_뗀다() throws {
        let first = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        var second = blank("B")
        second.addReference("계정", purpose: .account, valueID: first.item.fields[0].valueID)
        second.addReference("암호", purpose: .password, valueID: first.item.fields[1].valueID)
        var contents = try vaultContents(first, second)

        var form = RegisterForm.replacing(try XCTUnwrap(contents.item(id: second.item.id)), in: contents)
        XCTAssertEqual(form.sharedPlaces(at: 1), ["dev/A › 암호"])
        form.detachValue(at: 0)
        form.detachValue(at: 1)
        XCTAssertTrue(form.isDetached(at: 1))
        XCTAssertEqual(form.sharedPlaces(at: 1), [])
        form.fields[1].value = fixtureValue(2)
        try saveUnasked(try form.build(), in: &contents)

        let detached = try XCTUnwrap(contents.item(id: second.item.id)).fields
        XCTAssertFalse(detached.contains { first.item.fields.map(\.valueID).contains($0.valueID) }, "아직 A 의 값을 가리킨다")
        XCTAssertEqual(contents.value(id: detached[0].valueID)?.value, "dummy-user")
        XCTAssertTrue(contents.value(id: detached[1].valueID)?.value == fixtureValue(2), "바꾼 암호가 아니다")
        XCTAssertTrue(contents.value(id: first.item.fields[1].valueID)?.value == fixtureValue(1), "A 의 암호가 바뀌었다")
    }

    // 상황: 함께 쓰는 비밀 값을 화면에 내지 않은 채(「저장됨」) 연결만 끊고 저장한다.
    // 기대: 저장돼 있던 내용을 그대로 옮긴다. 빈 값이 되면 로그인이 깨진다.
    func test_비워_둔_비밀_줄을_떼어도_내용이_옮겨_간다() throws {
        let first = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        var second = blank("B")
        second.addReference("암호", purpose: .password, valueID: first.item.fields[1].valueID)
        var contents = try vaultContents(first, second)

        var form = RegisterForm.replacing(try XCTUnwrap(contents.item(id: second.item.id)), in: contents)
        XCTAssertTrue(form.keepsStoredValue(at: 0))
        form.detachValue(at: 0)
        try saveUnasked(try form.build(), in: &contents)
        let field = try XCTUnwrap(contents.item(id: second.item.id)?.fields.first)
        XCTAssertNotEqual(field.valueID, first.item.fields[1].valueID)
        XCTAssertTrue(contents.value(id: field.valueID)?.value == fixtureValue(1), "내용이 옮겨지지 않았다")
    }

    // 상황: 회전 보류(대상에서 이미 바꿨을 수 있는 새 값)가 남은 암호를 다른 값으로 저장한다.
    // 기대: 보류가 남는다. 보류를 지우면 대상의 새 값을 잃는다.
    func test_회전_보류가_남은_값은_다른_값으로_저장해도_보류가_남는다() throws {
        let first = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        let second = try webItem("b.example.com", name: "B", password: fixtureValue(2))
        var contents = try vaultContents(first, second)
        let proposed = PendingSecret(valueID: first.item.fields[1].valueID, value: fixtureValue(3))
        contents.pending = [proposed]

        var draft = ItemDraft(item: first.item)
        draft.values = [.text(fixtureValue(2), isSecret: true, name: "암호", id: proposed.valueID)]
        try saveUnasked(draft, in: &contents)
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

import XCTest
@testable import NookCore

/// 값과 참조 (ADR-0053 「도메인」 값 · 참조, 「흐름」 값 참조, 「결정과 근거」 필드는 늘 값을 참조한다, #1485).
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

    // 상황: 새 항목에 넣은 암호가 금고의 다른 항목 암호와 같다.
    // 기대: 저장 전에 「참조로 바꿀 후보」(어느 칸 · 어느 값 · 쓰는 항목)를 알리고 금고는 바꾸지 않는다.
    // 사람이 Touch ID 로 받아들이면 그 칸이 기존 값을 참조하고, 새로 만든 같은 값은 금고에서 빠진다.
    // 저절로 합치면 사람이 모르는 사이 두 항목이 함께 회전된다.
    func test_같은_값을_저장하면_참조_후보를_알리고_받아들이면_기존_값을_참조한다() throws {
        let existing = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        var contents = try vaultContents(existing)
        var form = RegisterForm.new
        form.name = "B"
        form.renameField(at: 0, to: "암호")
        form.fields[0].value = fixtureValue(1)
        let draft = try form.build()

        let candidates = contents.referenceCandidates(for: draft)
        XCTAssertEqual(candidates, [ReferenceCandidate(fieldName: "암호", valueID: existing.item.fields[1].valueID,
                                                       usedBy: [existing.item.id])])
        XCTAssertEqual(contents, try vaultContents(existing), "후보를 찾는 것만으로 금고를 바꾸지 않는다")

        try contents.save(draft)
        XCTAssertEqual(contents.values.count, 3, "받아들이기 전에는 단독 값이다")
        try contents.useReference(itemID: draft.item.id, fieldName: "암호", valueID: candidates[0].valueID)
        XCTAssertEqual(contents.values.count, 2)
        XCTAssertEqual(Set(contents.usages(ofValue: candidates[0].valueID).map(\.id)), [existing.item.id, draft.item.id])
        XCTAssertEqual(try contents.typingSteps(for: contents.item(id: draft.item.id)!), [.text(fixtureValue(1))])
        XCTAssertEqual(contents.referenceCandidates(for: ItemDraft(item: contents.item(id: draft.item.id)!)), [])
    }

    // 상황: 다른 값인데 내용만 비슷하거나(텍스트 · 파일 종류가 다름) 아예 다르다. 기대: 후보가 아니다.
    func test_종류나_내용이_다르면_참조_후보가_아니다() throws {
        var file = ItemDraft(item: VaultItem(environment: "", name: "server", destination: .none, fields: [], inputOrder: []))
        file.addFile("KEY", contents: Data(fixtureValue(1).utf8), fileName: "k.pem")
        let contents = try vaultContents(try webItem(password: fixtureValue(2)), file)
        var draft = ItemDraft(item: VaultItem(environment: "", name: "new", destination: .none, fields: [], inputOrder: []))
        draft.addText("암호", Data(fixtureValue(1).utf8).base64EncodedString())
        draft.addText("토큰", fixtureValue(3))
        XCTAssertEqual(contents.referenceCandidates(for: draft), [])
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

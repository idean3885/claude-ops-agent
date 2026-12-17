import XCTest
@testable import NookCore

/// 항목에서 값 추가 · 참조 (ADR-0053 「도메인」 값 · docs/design/secrets.md 「흐름」 값 참조 · 삭제 · 복구, ADR-0053 「결정과 근거」 값은 항목 안에서만 생긴다, #1507).
/// 진입은 항상 항목이다. 값은 「필드 추가」로만 생기고, 다른 항목의 값은 「참조 추가」(항목 목록 열 → 필드 열)로 가리킨다.
/// 값은 「항목 › 필드」로만 가리킨다. 실패 메시지에 값을 싣지 않는다: 문구는 같은지 · 포함하는지만 보고 출력하지 않는다.
final class ReferenceAdditionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// 이 항목에서 연 참조 추가 열 보기에서 그 항목 · 필드를 체크한 상태.
    private func board(_ contents: VaultContents, on itemID: UUID, source: UUID, field: String) throws -> ReferenceBoard {
        var board = ReferenceBoard(itemID: itemID)
        board.selectItem(source)
        XCTAssertNil(try check(&board, contents, field))
        return board
    }

    /// 지금 고른 항목의 필드 열에서 체크를 누른다. 이미 있는 값이면 그 필드 이름을 돌려준다.
    private func check(_ board: inout ReferenceBoard, _ contents: VaultContents, _ field: String) throws -> String? {
        let source = try XCTUnwrap(board.sourceItemID)
        let choice = try XCTUnwrap(contents.referenceFields(of: source, for: board.itemID).first { $0.name == field })
        return board.toggleField(choice, in: contents.item(id: board.itemID))
    }

    private func emptyItem(_ name: String) -> VaultItem {
        VaultItem(environment: "dev", name: name, destination: .none, fields: [], inputOrder: [])
    }

    // MARK: 참조 추가

    // 상황: 「도구」 항목에서 「참조 추가」 → 항목 목록 열에서 A → 필드 열에서 「암호」를 고르고 저장한다. 그 뒤 A 에서 암호를 회전한다.
    // 기대: 열은 항목 목록 → 필드 순으로 펼쳐지고, 도구에 A 의 암호와 같은 값을 가리키는 「암호」 필드가 생긴다(값은 늘지 않는다).
    // 회전한 값은 A · 도구 모두가 쓴다. 값이 복사되면 회전이 어긋나 한쪽 로그인이 막힌다.
    func test_참조를_추가하면_같은_값을_가리키는_필드가_생기고_값을_바꾸면_두_항목에_반영된다() throws {
        let source = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        let tool = toolItem(bundleID: "com.example.tool", name: "도구")
        var contents = try vaultContents(source, tool)
        let valueCount = contents.values.count

        var board = ReferenceBoard(itemID: tool.item.id)
        XCTAssertEqual(board.columns, [.items])
        board.selectItem(source.item.id)
        XCTAssertEqual(board.columns, [.items, .fields], "항목을 고르면 필드 열이 펼쳐진다")
        let fields = contents.referenceFields(of: source.item.id, for: tool.item.id)
        XCTAssertEqual(fields.map(\.name), ["아이디", "암호"])
        XCTAssertEqual(fields.map(\.purpose), [.account, .password])
        XCTAssertNil(try check(&board, contents, "암호"))
        XCTAssertEqual(board.rows.map(\.fieldName), ["암호"], "필드 이름 기본값은 원 필드 이름이다")
        XCTAssertEqual(board.rows.map(\.purpose), [.password], "용도 기본값은 원 필드 용도다")

        try contents.addReferences(board.additions())

        let saved = try XCTUnwrap(contents.item(id: tool.item.id))
        XCTAssertEqual(saved.field(named: "암호")?.valueID, source.item.fields[1].valueID)
        XCTAssertEqual(contents.values.count, valueCount, "참조 추가가 값을 만들었다")
        XCTAssertEqual(saved.inputOrder, [.field(name: "토큰"), .enter, .tab, .field(name: "암호")],
                       "새 텍스트 필드는 편집 화면의 「필드 추가」처럼 입력 순서 끝에 붙는다")

        var rotate = RegisterForm.replacing(source.item, in: contents)
        rotate.fillGenerated(fixtureValue(2), at: 1)
        try contents.save(try rotate.build())
        XCTAssertTrue(contents.text(contents.item(id: source.item.id), "암호") == fixtureValue(2), "원래 항목에 새 값이 없다")
        XCTAssertTrue(contents.text(contents.item(id: tool.item.id), "암호") == fixtureValue(2), "참조한 항목에 새 값이 없다")
    }

    // 상황: A 에서 「참조 추가」를 연다. 금고에는 A · B 와 삭제 예정 C 가 있다.
    // 기대: 항목 목록 열에는 B 만 있다. A 자신을 고르면 아무 열도 펼쳐지지 않고, A 자신 · C 를 가리키는 참조 추가는 저장되지 않는다.
    // 자기 값을 다시 가리키면 같은 값 필드가 둘이 되고, 삭제 예정 항목은 10분 뒤 사라질 항목이다.
    func test_이_항목과_삭제_예정_항목은_참조할_항목_목록에_없다() throws {
        let first = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        let second = try webItem("b.example.com", name: "B", password: fixtureValue(2))
        let gone = toolItem(bundleID: "com.example.tool", name: "C")
        var contents = try vaultContents(first, second, gone)
        contents.delete(id: gone.item.id, at: now)

        XCTAssertEqual(contents.referenceSources(for: first.item.id).map(\.id), [second.item.id])

        var board = ReferenceBoard(itemID: first.item.id)
        board.selectItem(first.item.id)
        XCTAssertEqual(board.columns, [.items], "이 항목 자신을 골랐는데 필드 열이 펼쳐졌다")
        XCTAssertEqual(board.additions(), [])

        let before = contents
        for (source, field) in [(first.item.id, "암호"), (gone.item.id, "토큰")] {
            let addition = ReferenceAddition(itemID: first.item.id, sourceItemID: source, sourceFieldName: field,
                                             fieldName: "새 필드", purpose: .general)
            XCTAssertThrowsError(try contents.addReferences([addition])) {
                XCTAssertEqual($0 as? VaultContents.ReferenceRejection, .unknownSource)
            }
        }
        XCTAssertEqual(contents, before)
    }

    // 상황: 도구에서 A 의 「아이디」 · 「암호」를 체크하고, 항목을 B 로 옮겨 「암호」를 또 체크한다. 줄 이름을 하나 고치고 하나를 지운 뒤 저장한다.
    // 기대: 항목을 옮겨도 쌓인 줄이 남고, 저장 한 번에 남은 줄이 모두 필드가 된다. 옮길 때 줄이 사라지면 필드마다 윈도우를 다시 열고
    // Touch ID 를 받아야 한다. 담은 줄끼리 이름이 겹치면 저장이 거부되므로 기본 이름은 서로 다르다.
    func test_여러_항목의_필드를_담아_한_번에_저장한다() throws {
        let first = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        let second = try webItem("b.example.com", name: "B", password: fixtureValue(2))
        let tool = toolItem(bundleID: "com.example.tool", name: "도구")
        var contents = try vaultContents(first, second, tool)
        let valueCount = contents.values.count

        var board = ReferenceBoard(itemID: tool.item.id)
        board.selectItem(first.item.id)
        XCTAssertNil(try check(&board, contents, "아이디"))
        XCTAssertNil(try check(&board, contents, "암호"))
        board.selectItem(second.item.id)
        XCTAssertNil(try check(&board, contents, "암호"))
        XCTAssertEqual(board.rows.map(\.fieldName), ["아이디", "암호", "암호 2"])

        board.setFieldName("B 암호", of: board.rows[2].id)
        board.removeRow(board.rows[0].id)
        try contents.addReferences(board.additions())

        let saved = try XCTUnwrap(contents.item(id: tool.item.id))
        XCTAssertEqual(saved.field(named: "암호")?.valueID, first.item.fields[1].valueID)
        XCTAssertEqual(saved.field(named: "B 암호")?.valueID, second.item.fields[1].valueID)
        XCTAssertNil(saved.field(named: "아이디"), "지운 줄이 저장됐다")
        XCTAssertEqual(contents.values.count, valueCount, "참조 추가가 값을 만들었다")
    }

    // 상황: 두 줄을 담고 한 줄의 이름을 이미 있는 「토큰」으로 고쳐 저장한다. 또는 한 줄의 이름을 비운다.
    // 기대: 겹치면 거부되고 금고는 그대로다. 일부만 저장되면 사람이 무엇이 들어갔는지 다시 확인해야 한다. 이름이 비면 저장할 것이 없다.
    func test_담은_줄_하나라도_저장할_수_없으면_모두_저장하지_않는다() throws {
        let source = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        let tool = toolItem(bundleID: "com.example.tool", name: "도구")
        var contents = try vaultContents(source, tool)
        let before = contents
        var board = try board(contents, on: tool.item.id, source: source.item.id, field: "아이디")
        XCTAssertNil(try check(&board, contents, "암호"))

        board.setFieldName("토큰", of: board.rows[1].id)
        XCTAssertThrowsError(try contents.addReferences(board.additions())) {
            XCTAssertEqual($0 as? VaultItem.Rejection, .duplicateFieldName)
        }
        XCTAssertEqual(contents, before, "일부 줄만 저장됐다")

        board.setFieldName(" ", of: board.rows[1].id)
        XCTAssertEqual(board.additions(), [])
    }

    // 상황: 도구가 이미 A 의 암호 값을 「pw」로 가리킨다. 도구에서 A 의 「암호」를 체크한다. 이어 A 의 「아이디」를 담은 뒤,
    // 같은 값을 가리키는 B 의 「계정」을 체크하고, 마지막으로 A 의 「아이디」를 다시 누른다.
    // 기대: 이미 있는 값은 줄을 더하지 않고 도구의 어느 필드인지 알려 준다. 담은 필드를 다시 누르면 줄이 사라진다.
    // 한 항목의 두 필드가 같은 값을 가리키면 한쪽을 고쳐도 둘 다 바뀌어 사람이 헷갈린다. 저장 요청으로 들어와도 거부된다.
    func test_이미_있는_값을_체크하면_담지_않고_어느_필드인지_알린다() throws {
        let source = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        var other = ItemDraft(item: emptyItem("B"))
        other.addReference("계정", purpose: .account, valueID: source.item.fields[0].valueID)
        var tool = toolItem(bundleID: "com.example.tool", name: "도구")
        tool.addReference("pw", purpose: .password, valueID: source.item.fields[1].valueID)
        var contents = try vaultContents(source, other, tool)
        let before = contents

        var board = ReferenceBoard(itemID: tool.item.id)
        board.selectItem(source.item.id)
        XCTAssertEqual(try check(&board, contents, "암호"), "pw")
        XCTAssertEqual(board.rows, [])

        XCTAssertNil(try check(&board, contents, "아이디"))
        board.selectItem(other.item.id)
        XCTAssertEqual(try check(&board, contents, "계정"), "아이디", "이미 담은 값을 또 담았다")
        XCTAssertEqual(board.rows.count, 1)

        board.selectItem(source.item.id)
        XCTAssertNil(try check(&board, contents, "아이디"))
        XCTAssertEqual(board.rows, [], "다시 누른 줄이 남았다")

        let addition = ReferenceAddition(itemID: tool.item.id, sourceItemID: source.item.id, sourceFieldName: "암호",
                                         fieldName: "암호", purpose: .password)
        XCTAssertThrowsError(try contents.addReferences([addition])) {
            XCTAssertEqual($0 as? VaultContents.ReferenceRejection, .alreadyReferenced)
        }
        XCTAssertEqual(contents, before)
    }

    // 상황: 이 항목에 이미 「암호」 필드(다른 값)가 있고, B 의 「암호」를 참조로 더하며 용도를 시크릿으로 바꾼다.
    // 기대: 새 필드 이름 기본값은 「암호 2」이고, 바꾼 용도로 저장된다. 이름이 겹치면 입력 순서가 어느 필드인지 가리키지 못한다.
    func test_필드_이름이_겹치면_구분하고_용도는_바꿀_수_있다() throws {
        let first = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        let second = try webItem("b.example.com", name: "B", password: fixtureValue(2))
        var contents = try vaultContents(first, second)
        var board = try board(contents, on: first.item.id, source: second.item.id, field: "암호")
        XCTAssertEqual(board.rows.map(\.fieldName), ["암호 2"])
        board.setPurpose(.secret, of: try XCTUnwrap(board.rows.first).id)

        try contents.addReferences(board.additions())
        let field = try XCTUnwrap(contents.item(id: first.item.id)?.field(named: "암호 2"))
        XCTAssertEqual(field.purpose, .secret)
        XCTAssertEqual(field.valueID, second.item.fields[1].valueID)
    }

    // 상황: 서버 항목의 파일 키 「KEY」를 다른 항목에서 참조로 더한다. 사람이 용도를 암호로 바꾸려 한다.
    // 기대: 열 보기의 용도는 파일 키에서 바뀌지 않고, 파일 키 값을 텍스트 용도로 가리키는 저장은 거부된다. 파일 키로 더하면
    // 입력 순서에 들어가지 않는다. 텍스트 용도로 가리키면 「입력」 · 「복사」가 PEM 을 꺼낸다.
    func test_파일_키는_파일_키_용도로만_가리킨다() throws {
        var server = ItemDraft(item: emptyItem("server"))
        server.addFile("KEY", contents: dummyKeyFile(), fileName: "k.pem")
        let tool = toolItem(bundleID: "com.example.tool", name: "도구")
        var contents = try vaultContents(server, tool)
        let before = contents

        var board = try board(contents, on: tool.item.id, source: server.item.id, field: "KEY")
        XCTAssertEqual(board.rows.map(\.purpose), [.fileKey])
        board.setPurpose(.password, of: try XCTUnwrap(board.rows.first).id)
        XCTAssertEqual(board.rows.map(\.purpose), [.fileKey], "파일 키의 용도를 텍스트 용도로 바꿨다")

        var text = try XCTUnwrap(board.additions().first)
        text.purpose = .password
        XCTAssertThrowsError(try contents.addReferences([text])) {
            XCTAssertEqual($0 as? VaultItem.Rejection, .purposeKindMismatch)
        }
        XCTAssertEqual(contents, before)

        try contents.addReferences(board.additions())
        let saved = try XCTUnwrap(contents.item(id: tool.item.id))
        XCTAssertEqual(saved.field(named: "KEY")?.purpose, .fileKey)
        XCTAssertEqual(saved.inputOrder, tool.item.inputOrder, "파일 키가 입력 순서에 들어갔다")
    }

    // MARK: 값은 항목 안에서만 생긴다

    // 상황: 항목을 저장하면서 어느 필드도 가리키지 않는 값을 함께 넘긴다(값만 따로 넣으려는 호출).
    // 기대: 그 값은 금고에 남지 않고, 금고의 모든 값은 가리키는 필드가 하나 이상이다. 참조 추가도 값을 만들지 않는다.
    // 참조 0 인 값이 남으면 화면 어디에서도 보이지 않는 비밀이 금고 · 백업에 실린다.
    func test_값은_항목의_필드로만_금고에_들어간다() throws {
        let item = try webItem(password: fixtureValue(1))
        var contents = try vaultContents(item)
        let orphan = VaultValue.text(fixtureValue(2), isSecret: true, name: "따로 만든 값")
        try contents.save(try XCTUnwrap(contents.item(id: item.item.id)), values: [orphan])

        XCTAssertNil(contents.value(id: orphan.id), "가리키는 필드가 없는 값이 금고에 남았다")
        XCTAssertTrue(contents.values.allSatisfy { !contents.usages(ofValue: $0.id).isEmpty }, "참조 0 인 값이 있다")
    }

    // MARK: 마지막 참조

    // 상황: 편집 화면에서 그 항목만 쓰던 필드 줄을 지우고 저장한다.
    // 기대: 저장 전에 그 값을 가리키던 「항목 › 필드」로 묻고, 취소하면 저장 · 삭제하지 않는다. 확인하면 값이 빠진다.
    // 묻지 않고 지우면 사람이 다시 쓸 값을 모르는 사이 잃는다.
    func test_마지막_참조가_사라지면_항목_필드로_확인받고_취소하면_그대로다() throws {
        let draft = try webItem(password: fixtureValue(1))
        var contents = try vaultContents(draft)
        let before = contents
        var form = RegisterForm.replacing(draft.item, in: contents)
        form.removeField(at: 1)
        let edited = try form.build()

        var asked: [String] = []
        XCTAssertNil(try contents.saveReferencingExisting(edited, confirm: { asked = $0; return false }))
        XCTAssertEqual(asked, ["dev/콘솔 › 암호"])
        XCTAssertEqual(contents, before, "취소했는데 금고가 바뀌었다")

        XCTAssertEqual(try contents.saveReferencingExisting(edited, confirm: { _ in true }), [])
        XCTAssertNil(contents.value(id: draft.item.fields[1].valueID))
    }

    // MARK: 항목 삭제

    // 상황: 항목 A 를 지운다. A 의 「아이디」 값은 A 만 쓰고, 「암호」 값은 B 도 쓴다.
    // 기대: 「이 항목만 쓰는 값 1개도 함께 지워집니다: dev/A › 아이디」로 묻는다(값 내용 없음). 취소하면 지우지 않는다.
    // 확인하면 삭제 예정이 되고, 복구하면 값도 그대로 쓰이며, 삭제 확정 때 A 만 쓰던 값만 빠진다.
    func test_항목을_지울_때_그_항목만_쓰는_값을_항목_필드로_확인받는다() throws {
        let first = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        var second = ItemDraft(item: emptyItem("B"))
        second.addReference("암호", purpose: .password, valueID: first.item.fields[1].valueID)
        var contents = try vaultContents(first, second)
        let before = contents

        var asked: [String] = []
        XCTAssertFalse(contents.delete(id: first.item.id, at: now) { asked = $0; return false })
        XCTAssertEqual(asked, ["dev/A › 아이디"])
        XCTAssertEqual(contents, before, "취소했는데 삭제 예정이 됐다")
        XCTAssertTrue(ValueRemovalNotice.itemDeletion(asked) == "이 항목만 쓰는 값 1개도 함께 지워집니다: dev/A › 아이디",
                      "항목 삭제 확인이 「항목 › 필드」가 아니다")

        XCTAssertTrue(contents.delete(id: first.item.id, at: now) { _ in true })
        XCTAssertNotNil(contents.item(id: first.item.id)?.deletedAt)
        try contents.restore(id: first.item.id, at: now.addingTimeInterval(60))
        XCTAssertTrue(try contents.typingSteps(for: contents.item(id: first.item.id)!) == [.text("dummy-user"), .tab, .text(fixtureValue(1))],
                      "복구하면 값도 그대로 쓰인다")

        contents.delete(id: first.item.id, at: now)
        contents.purge(at: now.addingTimeInterval(VaultContents.deletionGrace))
        XCTAssertNil(contents.value(id: first.item.fields[0].valueID))
        XCTAssertNotNil(contents.value(id: first.item.fields[1].valueID), "B 가 쓰는 값까지 지웠다")
    }

    // MARK: 값은 「항목 › 필드」로만 가리킨다

    // 상황: 한 값을 A 「암호」 · B 「pw」 · C 「암호」가 함께 가리킨다. 이미 있는 값 토스트 · 조회 화면 · 편집 화면 · 마지막 참조 · 항목 삭제 문구와
    // 참조 추가 열의 줄을 그린다.
    // 기대: 값은 「항목 › 필드」로 가리키고 여러 곳이면 「첫 경로 외 N」이다. 값 내용은 어디에도 없다.
    // 값 이름(이전 단계)으로 가리키면 「암호」가 여러 줄로 겹쳐 구분되지 않고, 내용이 있으면 화면에 비밀이 나온다.
    func test_값을_가리키는_문구는_항목_필드_경로이고_값_내용이_없다() throws {
        let first = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        var second = ItemDraft(item: emptyItem("B"))
        second.addReference("pw", purpose: .password, valueID: first.item.fields[1].valueID)
        var third = ItemDraft(item: emptyItem("C"))
        third.addReference("암호", purpose: .password, valueID: first.item.fields[1].valueID)
        let contents = try vaultContents(first, second, third)

        var draft = ItemDraft(item: emptyItem("새 항목"))
        draft.addText("암호", fixtureValue(1))
        var saving = contents
        let referenced = try XCTUnwrap(try saving.saveReferencingExisting(draft, confirm: { _ in false }))
        let overview = ItemOverview.make(first.item, in: contents, at: now)
        var editing = RegisterForm.replacing(first.item, in: contents)
        editing.fields[1].value = fixtureValue(3)

        let expected: [(String?, String)] = [
            (ExistingValueNotice.referenced(referenced), "이미 있는 값을 참조합니다: dev/A › 암호"),
            (ExistingValueNotice.duplicate(ValuePath.of(second.item, field: "pw")), "이미 있는 값입니다: dev/B › pw"),
            (overview.fields[1].reference, "함께 바뀌는 곳: dev/B › pw 외 1"),
            (editing.sharedChangeNotice(at: 1), "저장하면 함께 바뀝니다: dev/B › pw 외 1"),
            (ValueRemovalNotice.lastReference(["dev/A › 암호", "dev/B › 아이디"]), "더 쓰는 곳이 없는 값 2개가 함께 지워집니다: dev/A › 암호 외 1"),
        ]
        for (index, pair) in expected.enumerated() {
            XCTAssertTrue(pair.0 == pair.1, "문구 \(index) 가 「항목 › 필드」 형식이 아니다")
        }
        let columnLines = contents.referenceSources(for: third.item.id).map(ItemLabel.text)
            + contents.referenceFields(of: first.item.id, for: third.item.id).map { "\($0.name) \($0.purpose.label)" }
        let shown = (expected.map(\.1) + referenced + columnLines + [String(describing: draft)]).joined(separator: "\n")
        XCTAssertFalse(shown.contains(fixtureValue(1)) || shown.contains(fixtureValue(3)) || shown.contains("dummy-user"),
                       "값 내용이 문구에 있다")
    }

    // MARK: 값 이름

    // 상황: 이름 없는 값을 저장하려 한다.
    // 기대: 저장이 거부되고 금고는 그대로다. 형식 3 의 값은 이름을 가진다(새 값의 이름은 필드 이름).
    func test_값_이름은_필수다() throws {
        let item = try webItem()
        var contents = try vaultContents(item)
        let before = contents
        var stored = try XCTUnwrap(contents.item(id: item.item.id))
        let unnamed = VaultValue.text(fixtureValue(2), isSecret: true, name: " ")
        stored.fields[1].valueID = unnamed.id
        XCTAssertThrowsError(try contents.save(stored, values: [unnamed])) {
            XCTAssertEqual($0 as? VaultContents.ValueRejection, .emptyName)
        }
        XCTAssertEqual(contents, before)
    }

    // 상황: 형식 1 금고(필드가 값을 직접 가짐)를 새 앱이 연다.
    // 기대: 옮긴 값의 이름은 필드 이름이다. 형식 3 은 값마다 이름이 있어야 저장되므로, 이름 없이 옮기면 다음 저장이 거부된다.
    func test_형식_1_금고를_옮기면_값_이름은_필드_이름이다() throws {
        let body = """
        {"formatVersion":1,"pending":[],"items":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","environment":"dev","name":"콘솔",\
        "destination":{"none":{}},"fields":[{"name":"아이디","value":"dummy-user","isSecret":false},\
        {"name":"암호","value":"\(fixtureValue(1))","isSecret":true}],"inputOrder":[{"field":{"name":"아이디"}}]}]}
        """
        let contents = try JSONDecoder().decode(VaultContents.self, from: Data(body.utf8))
        let item = try XCTUnwrap(contents.items.first)
        XCTAssertEqual(item.fields.map { contents.value(id: $0.valueID)?.name }, ["아이디", "암호"])
        XCTAssertEqual(contents.formatVersion, VaultContents.currentFormatVersion)
    }

    // 상황: 형식 2 금고(값에 이름 없음)를 새 앱이 연다. 값 하나를 A 의 「암호」와 B 의 「pw」가 함께 쓰고, B 에는 따로 「암호」 값이 있다.
    // 기대: 값 이름은 처음 쓰는 필드의 이름으로 채우고, 같은 항목(B)의 두 값이 같은 이름이 되면 뒤 값에 번호를 붙여 가른다.
    // 다시 쓴 금고(형식 3)는 이름을 그대로 담는다. 같은 항목의 두 값이 같은 이름이면 이름으로 두 값을 가를 수 없다.
    func test_형식_2_금고를_옮기면_값_이름을_채우고_같은_항목_안에서는_가른다() throws {
        let first = try webItem("a.example.com", name: "A", password: fixtureValue(1))
        var second = ItemDraft(item: VaultItem(environment: "dev", name: "B", destination: .none, fields: [], inputOrder: []))
        second.addReference("pw", purpose: .password, valueID: first.item.fields[1].valueID)
        second.addText("암호", fixtureValue(2))
        let current = try vaultContents(first, second)

        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(current)) as? [String: Any])
        json["formatVersion"] = 2
        json["values"] = (json["values"] as? [[String: Any]])?.map { value -> [String: Any] in
            var value = value
            value["name"] = nil
            return value
        }
        let migrated = try JSONDecoder().decode(VaultContents.self, from: JSONSerialization.data(withJSONObject: json))

        func names(_ item: VaultItem) -> [String?] { item.fields.map { migrated.value(id: $0.valueID)?.name } }
        XCTAssertEqual(names(try XCTUnwrap(migrated.item(id: first.item.id))), ["아이디", "암호"])
        XCTAssertEqual(names(try XCTUnwrap(migrated.item(id: second.item.id))), ["암호", "암호 2"])
        XCTAssertEqual(migrated.formatVersion, 3)

        let reopened = try JSONDecoder().decode(VaultContents.self, from: JSONEncoder().encode(migrated))
        XCTAssertEqual(reopened, migrated)
    }

    // MARK: 용도 다시 맞추기

    // 상황: 이전 금고 · 키체인에서 옮긴 필드의 이름으로 용도를 다시 고른다.
    // 기대: 이름(대소문자 · 공백 · 하이픈 · 밑줄 무시)으로 아래 표의 용도가 된다. 시크릿이 든 이름은 키 이름이 함께 있어도 시크릿이다.
    // 맞는 규칙이 없으면 고르지 않는다.
    func test_필드_이름으로_용도를_고른다() {
        let table: [(String, Purpose?)] = [
            ("appkey", .appKey), ("App Key", .appKey), ("app-key", .appKey), ("NHN_APPKEY", .appKey), ("앱키", .appKey),
            ("secret", .secret), ("Secret Key", .secret), ("AWS_SECRET_ACCESS_KEY", .secret),
            ("token", .secret), ("access token", .secret), ("api key", .secret), ("API_TOKEN", .secret),
            ("access key", .appKey), ("AWS_ACCESS_KEY_ID", .appKey),
            ("user", .account), ("username", .account), ("id", .account), ("계정", .account), ("아이디", .account),
            ("url", .address), ("host", .address), ("endpoint", .address), ("address", .address), ("base-url", .address),
            ("password", .password), ("암호", .password),
            ("region", nil), ("tenant", nil), ("appid", nil), ("", nil),
        ]
        for (name, expected) in table {
            XCTAssertEqual(PurposeGuess.purpose(forFieldName: name), expected, "필드 이름 \(name)")
        }
    }

    // 상황: 옮긴 API 항목(appkey · secret 필드가 암호 용도)과 삭제 예정 항목이 있고, 사람이 「용도 다시 맞추기」에서 후보를 본다.
    // 기대: 보이는 항목의 암호 · 일반 필드(user 는 일반 용도) 중 이름이 가리키는 용도가 다른 것만 후보다. 승인(Touch ID)이 거절이면 아무것도 바꾸지 않고,
    // 승인하면 고른 줄만 바뀌어 항목이 API 자격 증명이 된다. 승인 없이 바뀌면 이름 짐작이 사람 모르게 인증 방식을 바꾼다.
    func test_용도_일괄_변경은_승인할_때만_고른_줄에_적용된다() throws {
        var api = ItemDraft(item: VaultItem(environment: "dev", name: "API", destination: .none, fields: [], inputOrder: []))
        api.addText("appkey", fixtureValue(1))
        api.addText("secret", fixtureValue(2))
        api.addText("region", "kr1", isSecret: false)
        api.addText("user", "dummy-user", isSecret: false, purpose: .general)
        let gone = toolItem(bundleID: "com.example.tool", name: "지운 항목")
        var contents = try vaultContents(api, gone)
        contents.delete(id: gone.item.id, at: now)
        let before = contents

        let changes = contents.purposeChanges
        XCTAssertEqual(changes.map(\.fieldName), ["appkey", "secret", "user"], "일반 용도 필드도 후보다")
        XCTAssertEqual(changes.map(\.suggested), [.appKey, .secret, .account])
        XCTAssertEqual(changes[0].line(in: contents), "dev · API · 필드 「appkey」: 암호 → 앱키")

        XCTAssertFalse(try contents.applyPurposeChanges(changes, approve: { false }))
        XCTAssertEqual(contents, before, "승인 없이 바뀌었다")

        XCTAssertTrue(try contents.applyPurposeChanges([changes[0]], approve: { true }))
        let saved = try XCTUnwrap(contents.item(id: api.item.id))
        XCTAssertEqual(saved.fields.map(\.purpose), [.appKey, .password, .general, .general])
        XCTAssertEqual(saved.credentialKind, .api)
    }
}

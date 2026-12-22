import XCTest
@testable import NookCore

/// 새 항목은 종류를 고르면 정해진 필드가 나오고, 필드마다 값을 넣거나 기존 값에 연결한다 (#1558).
final class KindFieldsTests: XCTestCase {
    private func contents(_ item: VaultItem, _ values: [VaultValue]) throws -> VaultContents {
        var contents = VaultContents()
        try contents.save(item, values: values)
        return contents
    }

    private func saved(_ kind: CredentialKind, _ filled: [Purpose: String]) throws -> ItemDraft {
        var form = RegisterForm.creating(kind)
        form.name = "항목"
        for index in form.fields.indices { form.fields[index].value = filled[form.purpose(at: index)] ?? "" }
        return try form.build()
    }

    /// 다른 항목이 쓰는 값 하나를 담은 금고와 그 연결.
    private func sharedPassword() throws -> (VaultContents, ValueLink, VaultValue) {
        let draft = try saved(.login, [.account: "me", .password: "p1"])
        let contents = try contents(draft.item, draft.values)
        let link = try XCTUnwrap(contents.valueLinks.first { $0.purpose == .password })
        return (contents, link, try XCTUnwrap(contents.value(id: link.valueID)))
    }

    // 상황: 종류를 고르고 값만 넣어 저장한다.
    // 기대: 필드 · 용도 · 순서가 종류대로이고 고른 종류로 저장된다. 어긋나면 어댑터가 엉뚱한 자리에 값을 넣는다.
    func test_종류를_고르면_정해진_필드로_저장된다() throws {
        let login = try saved(.login, [.account: "me", .password: "p"]).item
        XCTAssertEqual(login.fields.map(\.name), ["계정", "암호"])
        XCTAssertEqual(login.credentialKind, .login)
        XCTAssertEqual(login.inputOrder, [.field(name: "계정"), .tab, .field(name: "암호")])
        let api = try saved(.api, [.address: "https://a", .appKey: "k", .secret: "s"]).item
        XCTAssertEqual(api.fields.map(\.purpose), [.address, .appKey, .secret])
        XCTAssertEqual(api.credentialKind, .api)
        XCTAssertEqual(try saved(.general, [.general: "v"]).item.credentialKind, .general)
    }

    // 상황: 시크릿만 있는 API 를 등록하거나, 필요한 값을 빠뜨린다.
    // 기대: 비운 필드는 저장하지 않고, 고른 종류가 될 수 없으면 저장을 막고 무엇이 비었는지 알린다.
    func test_비운_필드는_빼고_종류에_필요한_값이_없으면_막는다() throws {
        XCTAssertEqual(try saved(.api, [.secret: "s"]).item.fields.map(\.name), ["시크릿"])
        for kind in CredentialKind.choices {
            XCTAssertThrowsError(try saved(kind, [:])) { XCTAssertEqual($0 as? RegisterForm.IncompleteKind, .init(kind: kind)) }
        }
        XCTAssertThrowsError(try saved(.ssh, [.address: "h", .account: "me"]))
    }

    // 상황: SSH 를 골라 파일 키를 넣고, 잘못 골라 다시 고른다.
    // 기대: 정해진 파일 키 자리에 들어가고 줄이 늘지 않는다.
    func test_파일_키는_정해진_자리에_들어간다() throws {
        var form = RegisterForm.creating(.ssh)
        form.name = "서버"
        for text in ["one", "two"] {
            try form.addFileKey(contents: Data(text.utf8), fileName: "\(text).pem", source: URL(fileURLWithPath: "/tmp/\(text).pem"))
        }
        XCTAssertEqual(form.fields.map(\.name), ["주소", "계정", "파일 키"])
        let draft = try form.build()
        XCTAssertEqual(draft.item.credentialKind, .ssh)
        XCTAssertEqual(draft.values.map(\.fileName), ["two.pem"])
        XCTAssertEqual(form.remainingOriginals(stored: draft.item, in: try contents(draft.item, draft.values)).map(\.fileName), ["two.pem"])
    }

    // 상황: 새 로그인 항목의 암호를 다른 항목의 암호에 연결한다.
    // 기대: 값을 복사하지 않고 같은 값을 가리켜, 원래 항목에서 바꾸면 함께 바뀐다.
    func test_연결한_필드는_같은_값을_가리킨다() throws {
        var (vault, link, stored) = try sharedPassword()
        var form = RegisterForm.creating(.login)
        form.name = "새 항목"
        form.fields[0].value = "other"
        form.link(link, stored: stored, at: 1)
        XCTAssertFalse(form.fields[1].value.contains("p1"), "가리는 값은 화면 상태에 싣지 않는다")
        let draft = try form.build()
        XCTAssertEqual(draft.item.field(named: "암호")?.valueID, stored.id)
        XCTAssertEqual(draft.values.map(\.value), ["other"])
        try vault.save(draft)
        try vault.save(try XCTUnwrap(vault.items.first), values: [VaultValue(id: stored.id, name: stored.name, kind: .text, value: "p2", isSecret: true, fileName: nil)])
        XCTAssertEqual(vault.value(id: try XCTUnwrap(vault.item(id: draft.item.id)?.field(named: "암호")).valueID)?.value, "p2")
    }

    // 상황: 비밀이 아닌 값(이관한 계정)과 파일 키에 연결한다. 화면 상태에는 비밀이 아닌 값도 싣지 않아 비어 있다.
    // 기대: 원래 값을 새로 쓰지 않는다. 쓰면 원래 항목의 값이 빈 값으로 덮인다.
    func test_비밀이_아닌_값과_파일_키도_연결만_하고_덮지_않는다() throws {
        let account = VaultValue(id: UUID(), name: "계정", kind: .text, value: "me", isSecret: false, fileName: nil)
        let key = VaultValue(id: UUID(), name: "파일 키", kind: .file, value: Data("k".utf8).base64EncodedString(), isSecret: true, fileName: "k.pem")
        var form = RegisterForm.creating(.ssh)
        form.name = "서버"
        for (index, stored) in [(1, account), (2, key)] {
            form.link(ValueLink(valueID: stored.id, path: "원래 항목 › \(stored.name)", purpose: form.purpose(at: index), isFile: stored.isFile), stored: stored, at: index)
        }
        let draft = try form.build()
        XCTAssertEqual(draft.item.fields.map(\.valueID), [account.id, key.id])
        XCTAssertTrue(draft.values.isEmpty)
    }

    // 상황: 연결한 뒤 마음을 바꿔 연결을 풀고 직접 입력한다.
    // 기대: 새 값이 생기고 원래 값은 그대로다. 남의 값을 덮으면 다른 항목이 깨진다.
    func test_연결을_풀고_입력하면_원래_값은_그대로다() throws {
        var (vault, link, stored) = try sharedPassword()
        var form = RegisterForm.creating(.login)
        form.name = "새 항목"
        form.link(link, stored: stored, at: 1)
        form.unlink(at: 1)
        form.fields[1].value = "mine"
        try vault.save(try form.build())
        XCTAssertEqual(vault.value(id: stored.id)?.value, "p1")
        XCTAssertEqual(vault.values.count, 3)
    }

    // 상황: 여러 필드가 연결할 값을 고른다.
    // 기대: 같은 용도가 먼저이고, 파일과 텍스트를 섞지 않으며, 이미 연결한 값은 다시 나오지 않는다.
    func test_고를_수_있는_값만_보인다() throws {
        let (vault, link, stored) = try sharedPassword()
        var form = RegisterForm.creating(.login)
        let links = vault.valueLinks
        XCTAssertEqual(form.linkChoices(at: 1, from: links).same, [link])
        XCTAssertEqual(form.linkChoices(at: 1, from: links).other.map(\.purpose), [.account])
        form.link(link, stored: stored, at: 1)
        XCTAssertFalse(form.linkChoices(at: 0, from: links).other.contains(link))
        let ssh = RegisterForm.creating(.ssh)
        XCTAssertTrue(ssh.linkChoices(at: 2, from: links).same.isEmpty && ssh.linkChoices(at: 2, from: links).other.isEmpty)
    }

    // 상황: 계정을 적은 뒤 종류를 바꾼다.
    // 기대: 같은 용도의 값과 연결은 남는다. 매번 비우면 다시 입력해야 한다.
    func test_종류를_바꿔도_같은_용도의_값은_남는다() throws {
        var form = RegisterForm.creating(.login)
        form.fields[0].value = "me"
        form.choose(.ssh)
        XCTAssertEqual(form.fields.map(\.value), ["", "me", ""])
    }
}

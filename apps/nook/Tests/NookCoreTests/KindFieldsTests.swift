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
        XCTAssertEqual(draft.values.map(\.content), ["other"])
        try vault.save(draft)
        try vault.save(try XCTUnwrap(vault.items.first), values: [VaultValue(id: stored.id, name: stored.name, kind: .text, content: "p2", isSecret: true, fileName: nil)])
        XCTAssertEqual(vault.value(id: try XCTUnwrap(vault.item(id: draft.item.id)?.field(named: "암호")).valueID)?.content, "p2")
    }

    // 상황: 비밀이 아닌 값(이관한 계정)과 파일 키에 연결한다. 화면 상태에는 비밀이 아닌 값도 싣지 않아 비어 있다.
    // 기대: 원래 값을 새로 쓰지 않는다. 쓰면 원래 항목의 값이 빈 값으로 덮인다.
    func test_비밀이_아닌_값과_파일_키도_연결만_하고_덮지_않는다() throws {
        let account = VaultValue(id: UUID(), name: "계정", kind: .text, content: "me", isSecret: false, fileName: nil)
        let key = VaultValue(id: UUID(), name: "파일 키", kind: .file, content: Data("k".utf8).base64EncodedString(), isSecret: true, fileName: "k.pem")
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
        XCTAssertEqual(vault.value(id: stored.id)?.content, "p1")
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

    // MARK: 로그인 URL (#1564)

    // 상황: 로그인 항목에 접속할 URL 을 함께 등록하고 「입력」한다.
    // 기대: 로그인 종류 그대로 저장되고 계정 · 암호만 친다. URL 까지 치면 로그인 화면의 다른 입력란에 들어간다.
    func test_로그인_URL_은_저장하되_입력하지_않는다() throws {
        let draft = try saved(.login, [.account: "me", .password: "p", .address: "https://a.example.com"])
        XCTAssertEqual(draft.item.fields.map(\.name), ["계정", "암호", "URL"])
        XCTAssertEqual(draft.item.credentialKind, .login)
        XCTAssertNil(draft.item.deliveryAdapter, "URL 이 있어도 에이전트의 API 요청 대상이 되지 않는다")
        let contents = try contents(draft.item, draft.values)
        XCTAssertEqual(try contents.typingSteps(for: draft.item), [.text("me"), .tab, .text("p")])
    }

    // 상황: 이전에 편집 · 참조 추가로 주소를 더해, 저장된 입력 순서에 주소가 들어 있는 로그인 항목이 있다.
    // 기대: 주소가 앞 · 가운데 · 끝 어디에 있어도 이어진 Tab 하나와 함께 빠진다. Tab 이 남으면 입력란을 건너뛴다.
    func test_저장된_입력_순서의_로그인_주소도_입력하지_않는다() throws {
        let draft = try saved(.login, [.account: "me", .password: "p", .address: "https://a.example.com"])
        let account = VaultItem.InputStep.field(name: "계정"), password = VaultItem.InputStep.field(name: "암호"), url = VaultItem.InputStep.field(name: "URL")
        for order in [[url, .tab, account, .tab, password, .enter], [account, .tab, url, .tab, password, .enter], [account, .tab, password, .tab, url, .enter]] {
            var item = draft.item
            item.inputOrder = order
            XCTAssertEqual(item.deliveryOrder, [account, .tab, password, .enter])
        }
    }

    // 상황: 접속 주소까지 입력하던 도구의 로그인 항목을 저장한 뒤, 다시 열어 주소의 용도를 「일반」으로 바꾼다.
    // 기대: 주소를 다시 입력한다. 저장할 때 순서에서 지워지면 되살릴 길이 없다.
    func test_용도를_일반으로_바꾸면_다시_입력한다() throws {
        let draft = try saved(.login, [.account: "me", .password: "p", .address: "db.example.com"])
        var form = RegisterForm.replacing(draft.item, in: try contents(draft.item, draft.values))
        XCTAssertEqual(try form.build().item.deliveryOrder, [.field(name: "계정"), .tab, .field(name: "암호")])
        form.fields[2].purpose = .general
        XCTAssertEqual(try form.build().item.deliveryOrder, [.field(name: "계정"), .tab, .field(name: "암호"), .tab, .field(name: "URL")])
    }

    // 상황: 주소를 가진 API 항목의 입력 순서를 본다.
    // 기대: 그대로다. 안내 값인 것은 로그인 URL 뿐이다.
    func test_로그인이_아닌_항목의_주소는_그대로다() throws {
        let api = try saved(.api, [.address: "https://a", .secret: "s"]).item
        XCTAssertEqual(api.deliveryOrder, [.field(name: "주소"), .tab, .field(name: "시크릿")])
    }

    // 상황: 계정 · 시크릿을 Basic 인증으로 쓰는 API 항목에 다른 곳의 주소를 더한다.
    // 기대: 호출 주소와 헤더가 그대로다. 바뀌면 쓰던 API 호출이 깨지거나 자격 증명이 다른 곳으로 간다.
    func test_주소를_더해도_API_호출은_그대로다() throws {
        let scheme = AuthScheme(baseURL: "https://ci.example.com", placements: [.basic(account: .account, password: .secret)])
        var draft = ItemDraft(item: VaultItem(environment: "", name: "ci", destination: .none, fields: [], inputOrder: []))
        draft.addText("계정", "me", purpose: .account)
        draft.addText("토큰", "t", purpose: .secret)
        func request() throws -> BuiltAPIRequest {
            let vault = try contents(draft.item, draft.values)
            return try APIRequest.build(scheme, method: "GET", path: "/api/json", fields: vault.resolvedFields(of: draft.item))
        }
        let before = try request()
        draft.addText("URL", "https://other.example.com", purpose: .address)
        let after = try request()
        XCTAssertEqual(draft.item.credentialKind, .api)
        XCTAssertEqual(after.url, before.url)
        XCTAssertEqual(after.headers.map(\.1), before.headers.map(\.1))
    }

    // 상황: URL 이 없는 기존 로그인 항목을 고치며 「URL 추가」를 누른다.
    // 기대: 비워 두면 항목이 그대로이고, 적으면 URL 만 늘고 입력하는 값은 같다.
    func test_기존_로그인_항목에_URL_을_더한다() throws {
        let draft = try saved(.login, [.account: "me", .password: "p"])
        let vault = try contents(draft.item, draft.values)
        var form = RegisterForm.replacing(draft.item, in: vault)
        form.addURL()
        XCTAssertFalse(form.offersURL)
        XCTAssertFalse(form.hidesValue(at: 2))
        XCTAssertEqual(try form.build().item, draft.item)
        form.fields[2].value = "https://a.example.com"
        let edited = try form.build()
        XCTAssertEqual(edited.item.fields.map(\.purpose), [.account, .password, .address])
        XCTAssertEqual(edited.item.deliveryOrder, draft.item.deliveryOrder)
        XCTAssertFalse(RegisterForm.creating(.login).offersURL)
    }

    // 상황: 금고 목록에서 어디에 쓰는 계정인지 찾는다.
    // 기대: 로그인 항목은 URL 이 보이고, URL 이 없거나 로그인이 아니면 이름만 보인다.
    func test_목록에_로그인_URL_이_보인다() throws {
        let drafts = [try saved(.login, [.account: "a", .password: "p", .address: " https://a.example.com "]),
                      try saved(.login, [.account: "b", .password: "p"]),
                      try saved(.api, [.address: "https://api", .secret: "s"])]
        var vault = VaultContents()
        for draft in drafts { try vault.save(draft) }
        let rows = ItemListRow.rows(drafts.map(\.item), at: Date(), urls: vault.loginURLs)
        XCTAssertEqual(rows.map(\.url), ["https://a.example.com", nil, nil])
    }
}

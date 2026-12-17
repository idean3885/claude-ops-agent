import XCTest
@testable import NookCore

/// 등록 화면 (#1426, #1466, #1472): 이름 하나와 「키 이름 · 값」 줄 N개, 메모, 허용 명령을 받는다.
/// 수정으로 열면 비밀 텍스트 키 값은 화면에 내지 않고, 비워 둔 채 저장하면 저장된 값이 남는다.
final class RegisterFormTests: XCTestCase {
    // 상황: 처음 등록하는 사람이 이름과 값만 넣고 키 이름은 비운 채 저장한다.
    // 기대: 환경은 빈 값 · 목적지 없음(등록 화면에 그 칸이 없다), 키 이름은 줄 순서의 「키N」, 새 키는 비밀이다.
    // 키 이름이 비면 입력 순서가 가리킬 이름이 없어 저장이 막히고, 새 키가 보이는 칸이면 값이 화면에 드러난다.
    func test_새_항목은_빈_환경과_목적지_없음으로_저장하고_빈_키_이름은_키N_으로_채운다() throws {
        var form = RegisterForm.new
        form.name = "콘솔"
        form.fields[0].value = fixtureValue(1)
        form.addKey()
        form.renameField(at: 1, to: "token")
        form.fields[1].value = fixtureValue(2)
        let draft = try form.build()
        let item = draft.item
        XCTAssertEqual(item.environment, "")
        XCTAssertEqual(item.destination, .none)
        XCTAssertEqual(item.fields.map(\.name), ["키1", "token"])
        XCTAssertEqual(draft.values.map(\.isSecret), [true, true])
        XCTAssertEqual(item.inputOrder, [.field(name: "키1"), .tab, .field(name: "token")])
    }

    // 수정으로 열어도 지금 비밀 값이 화면에 나오지 않아야 한다. 이름 칸에는 이름만 보이고 비밀이 아닌 키 · 메모는 채운다.
    // 비밀 키를 비워 둔 채 저장하면 저장된 값이 남는다. 빈 값으로 덮으면 다른 값만 고치려던 사람이 암호를 잃는다.
    func test_수정은_비밀_텍스트_키_값을_화면에_내지_않고_비워_두면_저장된_값을_남긴다() throws {
        var draft = try webItem("argocd.a.localhost:18440", password: fixtureValue(9))
        draft.item.memo = "host: 10.0.0.1"
        let item = draft.item
        let contents = try vaultContents(draft)
        let form = RegisterForm.replacing(item, in: contents)
        XCTAssertEqual(form.editingID, item.id)
        XCTAssertEqual(form.name, item.name)
        XCTAssertEqual(form.fields.map(\.value), ["dummy-user", ""])
        XCTAssertTrue(form.keepsStoredValue(at: 1))
        XCTAssertFalse(form.keepsStoredValue(at: 0))
        XCTAssertEqual(form.memo, "host: 10.0.0.1")
        let saved = try form.build()
        XCTAssertEqual(saved.item.id, item.id)
        XCTAssertEqual(saved.values, [], "바꾸지 않은 칸은 값을 다시 쓰지 않고 참조만 남긴다")
        XCTAssertEqual(saved.stored("암호", in: contents)?.value, fixtureValue(9))
    }

    // 새 항목의 빈 키는 저장된 값이 없으니 빈 값 그대로다. 수정에서 키를 지우면 그 값은 사라진다(빈 값으로 만드는 길).
    func test_새_항목의_빈_키는_빈_값이고_수정에서_지운_키는_사라진다() throws {
        var form = RegisterForm.new
        form.name = "콘솔"
        XCTAssertFalse(form.keepsStoredValue(at: 0))
        XCTAssertEqual(try form.build().storedValues(), [""])

        let original = try webItem(password: fixtureValue(9))
        let contents = try vaultContents(original)
        var edit = RegisterForm.replacing(original.item, in: contents)
        edit.removeField(at: 1)
        edit.addKey()
        XCTAssertFalse(edit.keepsStoredValue(at: 1))
        XCTAssertEqual(try edit.build().storedValues(in: contents), ["dummy-user", ""])
    }

    // 줄을 지우거나 키 이름을 바꾸면 입력 순서가 따라가야 저장 검사에 걸리지 않는다.
    func test_줄을_지우거나_키_이름을_바꾸면_입력_순서가_따라간다() throws {
        let draft = try webItem()
        var form = RegisterForm.replacing(draft.item, in: try vaultContents(draft))
        form.renameField(at: 0, to: "계정")
        XCTAssertEqual(form.inputOrder, [.field(name: "계정"), .tab, .field(name: "암호")])
        form.removeField(at: 1)
        XCTAssertEqual(form.inputOrder, [.field(name: "계정"), .tab])
    }

    // 상황: 편집 화면에서 저장된 항목의 필드 줄을 위아래로 옮긴다(#1485).
    // 기대: 줄 순서와 줄마다 저장된 값이 함께 옮겨지고, 저장하면 옮긴 순서대로 입력한다. 값이 함께 옮겨지지 않으면 저장할 때 아이디와 암호가 서로 바뀌고,
    // 입력 순서가 따라오지 않으면 화면에 보이는 것과 다른 순서로 쳐져 암호가 아이디 입력란에 들어간다.
    func test_필드_줄을_옮기면_값이_함께_옮겨지고_저장하면_그_순서대로_입력한다() throws {
        let draft = try webItem(password: fixtureValue(9))
        let contents = try vaultContents(draft)
        var form = RegisterForm.replacing(draft.item, in: contents)
        form.moveField(at: 1, by: -1)
        XCTAssertEqual(form.fields.map(\.name), ["암호", "아이디"])
        let built = try form.build()
        XCTAssertEqual(built.item.inputOrder, [.field(name: "암호"), .tab, .field(name: "아이디")])
        var saved = contents
        try saved.save(built)
        XCTAssertEqual(try saved.typingSteps(for: built.item), [.text(fixtureValue(9)), .tab, .text("dummy-user")])
        XCTAssertEqual(built.item.fields.map(\.name), ["암호", "아이디"])
        XCTAssertEqual(built.storedValues(in: contents), [fixtureValue(9), "dummy-user"])
        form.moveField(at: 0, by: -1)
        XCTAssertEqual(form.fields.map(\.name), ["암호", "아이디"], "범위 밖 이동은 무시한다")
    }

    // 상황: 호스트 같은 부가 정보를 메모에 적는다. 기대: 항목과 함께 저장된다. 공백만이면 메모 없음이다.
    func test_메모는_항목과_함께_저장되고_공백만이면_없음이다() throws {
        var form = RegisterForm.new
        form.name = "db"
        form.fields[0].value = fixtureValue(1)
        form.memo = "host: db.example.com\nport: 5432"
        XCTAssertEqual(try form.build().item.memo, "host: db.example.com\nport: 5432")
        form.memo = " \n "
        XCTAssertNil(try form.build().item.memo)
    }
}

/// 등록 화면의 에이전트 설정 (#1468, #1472).
final class RegisterFormAgentTests: XCTestCase {
    // 수정으로 열어도 허용 목록과 환경 변수 이름은 그대로 채워진다. 비우면 저장할 때 에이전트 설정이 사라진다.
    func test_수정으로_열면_허용_목록과_환경_변수_이름을_채운다() throws {
        var draft = ItemDraft(item: VaultItem(environment: "dev", name: "api", destination: .none, fields: [], inputOrder: [],
                                              allowedCommands: [AllowedCommand(executable: "/usr/bin/kubectl", argumentPrefix: ["get", "pods"])]))
        draft.addText("암호", fixtureValue(1), environmentName: "PASSWORD")
        let form = RegisterForm.replacing(draft.item, in: try vaultContents(draft))
        XCTAssertEqual(form.allowedCommands, [.init(executable: "/usr/bin/kubectl", argumentPrefix: "get pods")])
        XCTAssertEqual(form.fields[0].environmentName, "PASSWORD")
        XCTAssertEqual(form.fields[0].value, "")
    }

    // 화면의 인자 앞부분은 공백으로 나눈 한 줄이고, 빈 명령 줄은 버린다. 영문 키 이름은 대문자 · 밑줄의 환경 변수가 된다.
    func test_저장하면_인자_앞부분을_나누고_영문_키_이름은_기본_환경_변수를_쓴다() throws {
        var form = RegisterForm.new
        form.name = "api"
        form.renameField(at: 0, to: "api key")
        form.fields[0].value = fixtureValue(1)
        form.allowedCommands = [.init(executable: " /usr/bin/kubectl ", argumentPrefix: " get   pods "), .init()]
        let item = try form.build().item
        XCTAssertEqual(item.allowedCommands, [AllowedCommand(executable: "/usr/bin/kubectl", argumentPrefix: ["get", "pods"])])
        XCTAssertNil(item.fields[0].environmentName)
        XCTAssertEqual(item.fields[0].effectiveEnvironmentName, "API_KEY")
    }

    // 상황: 허용 명령을 둔 항목의 키 이름을 비우거나(「키1」) 한글로 짓는다.
    // 기대: 환경 변수 이름을 만들 수 없어 저장하지 않는다. 저장되면 nook run 이 실행 때마다 거부한다.
    func test_허용_명령이_있는데_한글_키_이름이면_저장하지_않는다() {
        var form = RegisterForm.new
        form.name = "api"
        form.fields[0].value = fixtureValue(1)
        form.allowedCommands = [.init(executable: "/usr/bin/curl")]
        XCTAssertThrowsError(try form.build()) { XCTAssertEqual($0 as? VaultItem.Rejection, .missingEnvironmentName) }
        form.renameField(at: 0, to: "암호")
        XCTAssertEqual(try form.build().item.fields[0].effectiveEnvironmentName, "PASSWORD")
    }

    // 셸 · env 를 넣으려 하면 경고한다(막지는 않는다).
    func test_셸이나_env_를_넣으면_경고_대상이다() {
        XCTAssertTrue(RegisterForm.CommandDraft(executable: "/bin/bash").runsArbitraryCommands)
        XCTAssertTrue(RegisterForm.CommandDraft(executable: "/usr/bin/env", argumentPrefix: "FOO=1").runsArbitraryCommands)
        XCTAssertFalse(RegisterForm.CommandDraft(executable: "/usr/bin/curl").runsArbitraryCommands)
    }
}

/// 등록 화면이 받지 않는 것의 보존 (#1472). 등록 화면은 환경 · 목적지 · Tab 과 Enter 의 자리 · 환경 변수 이름을 받지 않으므로,
/// 고쳐 저장할 때 저장돼 있던 것을 그대로 저장해야 한다. 잃으면 화면에서 되살릴 길이 없다.
final class RegisterFormPreservationTests: XCTestCase {
    /// 환경 · 목적지 · 이전 버전에서 사람이 고친 입력 순서(화면과 다른 순서, Enter 포함, 순서에서 뺀 칸 host) · 칸별 환경 변수 이름 · 보이는 칸이 있는 항목.
    private func customizedItem() -> ItemDraft {
        var draft = ItemDraft(item: VaultItem(environment: "prod", name: "db",
                                              destination: .tool(bundleID: "com.example.dbtool", displayName: "DB 도구"), fields: [],
                                              inputOrder: [.field(name: "password"), .tab, .field(name: "user"), .enter]))
        draft.addText("user", "dummy-user", isSecret: false, purpose: .account, environmentName: "DB_USER")
        draft.addText("password", fixtureValue(1), environmentName: "DB_PASS")
        draft.addText("host", "db.example.com", isSecret: false, purpose: .address)
        return draft
    }

    private func customizedForm() throws -> RegisterForm {
        let draft = customizedItem()
        return RegisterForm.replacing(draft.item, in: try vaultContents(draft))
    }

    // 상황: 값이 바뀌어 수정으로 열고 비밀 키만 다시 넣어 저장한다.
    // 기대: 환경 · 목적지 · Tab 과 Enter 의 자리 · 순서에서 뺀 칸 · 환경 변수 이름 · 키별 비밀 여부가 그대로다. 필드는 화면에 보이는 순서대로 입력한다.
    // 잃으면 목록 줄(환경 · 이름) · 단축키 입력 순서 · 에이전트 실행 설정이 깨지고, 보이던 칸이 가려진다.
    func test_수정으로_열어_값만_넣고_저장하면_환경_목적지_입력_순서_환경_변수_이름을_그대로_저장한다() throws {
        let original = customizedItem()
        let item = original.item
        let contents = try vaultContents(original)
        var form = RegisterForm.replacing(item, in: contents)
        XCTAssertEqual(form.name, "db")
        form.fields[1].value = fixtureValue(2)
        let draft = try form.build()
        let saved = draft.item
        XCTAssertEqual(saved.environment, item.environment)
        XCTAssertEqual(saved.destination, item.destination)
        XCTAssertEqual(saved.inputOrder, [.field(name: "user"), .tab, .field(name: "password"), .enter])
        XCTAssertEqual(saved.fields.map(\.environmentName), ["DB_USER", "DB_PASS", nil])
        XCTAssertEqual(saved.fields.map(\.purpose), [.account, .password, .address])
        XCTAssertEqual(saved.fields.map { draft.stored($0.name, in: contents)?.isSecret }, [false, true, false])
    }

    // 상황: 키 셋을 넣어 새 항목을 등록한다(마지막 키는 이름을 비운다).
    // 기대: 입력 순서는 키 순서대로 키 → Tab → 키. 입력 순서를 화면에서 받지 않으므로 이 기본값이 없으면 Enter 로 아무것도 입력되지 않는다.
    func test_새_항목의_입력_순서는_키_순서대로_키_Tab_키다() throws {
        var form = RegisterForm.new
        form.name = "db"
        form.renameField(at: 0, to: "user")
        form.addKey()
        form.renameField(at: 1, to: "password")
        form.addKey()
        for index in form.fields.indices { form.fields[index].value = fixtureValue(index) }
        let saved = try form.build().item
        XCTAssertEqual(saved.inputOrder, [.field(name: "user"), .tab, .field(name: "password"), .tab, .field(name: "키3")])
        XCTAssertEqual(saved.fields.map(\.effectiveEnvironmentName), ["USER", "PASSWORD", nil])
    }

    // 상황: 고친 입력 순서가 있는 항목에 키 하나를 더하고, 키 하나는 이름을 바꾼다.
    // 기대: Tab · Enter 의 자리는 그대로 두고 화면에 보이는 순서대로 입력하며, 새 키는 끝에 Tab · 키로 붙는다. 원래 순서에 없던 칸(host)은 계속 빠져 있다.
    func test_수정에서_키를_더하면_저장된_입력_순서_끝에_Tab_과_새_키가_붙는다() throws {
        var form = try customizedForm()
        form.fields[1].value = fixtureValue(2)
        form.renameField(at: 0, to: "account")
        form.addKey()
        form.renameField(at: 3, to: "otp")
        form.fields[3].value = fixtureValue(3)
        let saved = try form.build().item
        XCTAssertEqual(saved.inputOrder, [.field(name: "account"), .tab, .field(name: "password"), .enter, .tab, .field(name: "otp")])
        XCTAssertEqual(saved.destination, customizedItem().item.destination)
        XCTAssertEqual(saved.environment, "prod")
    }

    // 상황: 입력 순서에 있는 키의 이름을 지워 「키N」이 된다. 기대: 입력 순서도 그 이름을 따라가 저장이 막히지 않는다.
    func test_입력_순서에_있는_키_이름을_비우면_순서도_키N_을_따른다() throws {
        var form = try customizedForm()
        form.renameField(at: 0, to: "")
        let saved = try form.build().item
        XCTAssertEqual(saved.inputOrder, [.field(name: "키1"), .tab, .field(name: "password"), .enter])
    }
}

/// 키마다 새 값 생성과 이전 회전의 보류 (#1472). 회전은 수정 화면의 「생성」으로 하고 저장이 확정이다.
final class RegisterFormRotationTests: XCTestCase {
    // 상황: 비밀 키가 둘(access-key · secret-key)인 항목에서 secret-key 만 회전한다. 수정 화면을 열어 그 키만 생성하고 저장한다.
    // 기대: 생성한 키만 새 값이고, 비워 둔 access-key 는 저장돼 있던 값 그대로다.
    // 빈 값으로 덮이면 회전할 때마다 다른 키를 잃고, 사람은 값이 화면에 없어 알아채지 못한다.
    func test_키_하나만_생성해_저장해도_비워_둔_다른_비밀_키_값은_그대로다() throws {
        var draft = ItemDraft(item: VaultItem(environment: "dev", name: "api", destination: .none, fields: [],
                                              inputOrder: [.field(name: "access-key"), .tab, .field(name: "secret-key")]))
        draft.addText("access-key", fixtureValue(1), purpose: .appKey)
        draft.addText("secret-key", fixtureValue(2), purpose: .secret)
        let item = draft.item
        var contents = try vaultContents(draft)
        var form = RegisterForm.replacing(item, in: contents)
        XCTAssertEqual(form.fields.map(\.value), ["", ""])
        form.fillGenerated(fixtureValue(3), at: 1)
        try contents.save(try form.build())
        let saved = try XCTUnwrap(contents.item(id: item.id))
        XCTAssertEqual(contents.text(saved, "access-key"), fixtureValue(1))
        XCTAssertEqual(contents.text(saved, "secret-key"), fixtureValue(3))
        XCTAssertEqual(contents.values.count, 2, "이전 값은 남기지 않는다")
    }

    // 상황: 「생성」으로 새 값을 넣고, 목적지에서 그 값으로 바꾼 뒤 저장하지 않고 닫으려 한다.
    // 기대: 닫기 전에 물어야 한다. 묻지 않으면 목적지는 새 값인데 금고는 이전 값이라 다음 로그인이 막힌다.
    func test_생성한_값이_칸에_남아_있고_저장하지_않았으면_닫기_전에_묻는다() throws {
        let draft = try webItem()
        var form = RegisterForm.replacing(draft.item, in: try vaultContents(draft))
        XCTAssertFalse(form.hasUnsavedGeneratedValue)
        form.fillGenerated(fixtureValue(5), at: 1)
        XCTAssertEqual(form.fields[1].value, fixtureValue(5))
        XCTAssertTrue(form.hasUnsavedGeneratedValue)
    }

    // 상황: 생성한 값을 다른 값으로 덮었거나 그 줄을 지웠다. 기대: 잃을 생성 값이 없으니 묻지 않는다. 저장 뒤 새 화면도 묻지 않는다.
    func test_생성한_값을_덮거나_줄을_지우면_묻지_않는다() throws {
        let draft = try webItem()
        var form = RegisterForm.replacing(draft.item, in: try vaultContents(draft))
        form.fillGenerated(fixtureValue(5), at: 1)
        form.fields[1].value = fixtureValue(6)
        XCTAssertFalse(form.hasUnsavedGeneratedValue)
        form.fillGenerated(fixtureValue(7), at: 1)
        form.removeField(at: 1)
        XCTAssertFalse(form.hasUnsavedGeneratedValue)
        XCTAssertFalse(RegisterForm.new.hasUnsavedGeneratedValue)
    }

    // 상황: 이전 버전의 팝오버 회전으로 목적지는 새 값으로 바꿨고 금고에는 보류로만 남아 있다. 수정 화면을 연다.
    // 기대: 그 키 옆에 보류가 보이고, 넣고 저장하면 키 값이 보류 값이 되며 금고의 보류가 지워진다.
    func test_보류_값을_넣고_저장하면_그_키의_값이_되고_보류가_지워진다() throws {
        let draft = try webItem(password: fixtureValue(1))
        let item = draft.item
        var contents = try vaultContents(draft)
        contents.pending = [PendingSecret(valueID: item.fields[1].valueID, value: fixtureValue(2))]
        var form = RegisterForm.replacing(item, in: contents, pending: Rotation.pending(contents, itemID: item.id))
        XCTAssertEqual(form.pendingFieldIndex, 1)
        XCTAssertEqual(form.fields[1].value, "")
        form.insertPending()
        XCTAssertTrue(form.pendingInserted)
        try contents.save(try form.build())
        XCTAssertEqual(contents.text(contents.item(id: item.id), "암호"), fixtureValue(2))
        XCTAssertEqual(contents.pending, [])
    }

    // 상황: 보류가 있는 항목의 다른 값(메모)만 고쳐 저장한다. 기대: 보류는 남는다. 목적지에서 이미 바꾼 새 값일 수 있어 지우면 잃는다.
    func test_보류를_넣지_않고_저장하면_보류가_남는다() throws {
        let draft = try webItem(password: fixtureValue(1))
        let item = draft.item
        let pending = PendingSecret(valueID: item.fields[1].valueID, value: fixtureValue(2))
        var contents = try vaultContents(draft)
        contents.pending = [pending]
        var form = RegisterForm.replacing(item, in: contents, pending: pending)
        form.memo = "메모"
        try contents.save(try form.build())
        XCTAssertEqual(contents.pending, [pending])
    }

    // 상황: 보류가 가리키던 키를 지우고 저장하거나 항목을 지운다(삭제 확정). 기대: 넣을 자리(값)가 없어진 보류는 지운다.
    // 삭제 예정인 동안에는 복구할 수 있어 보류를 남긴다.
    func test_보류가_가리키는_키나_항목을_지우면_보류도_지운다() throws {
        let draft = try webItem(password: fixtureValue(1))
        let item = draft.item
        let pending = PendingSecret(valueID: item.fields[1].valueID, value: fixtureValue(2))
        var contents = try vaultContents(draft)
        contents.pending = [pending]
        var form = RegisterForm.replacing(item, in: contents, pending: pending)
        form.removeField(at: 1)
        try contents.save(try form.build())
        XCTAssertEqual(contents.pending, [])

        contents = try vaultContents(draft)
        contents.pending = [pending]
        let deletedAt = Date(timeIntervalSince1970: 1_800_000_000)
        contents.delete(id: item.id, at: deletedAt)
        XCTAssertEqual(contents.pending, [pending])
        contents.purge(at: deletedAt.addingTimeInterval(VaultContents.deletionGrace))
        XCTAssertEqual(contents.pending, [])
    }

    // 보류는 금고 파일에 담겨 앱을 다시 켜도 남고, 수정 화면에서 넣어 저장하면 파일에서도 지워진다.
    func test_보류는_금고_파일에_남고_넣어_저장하면_파일에서_지워진다() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-pending-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let draft = try webItem(password: fixtureValue(1))
        let item = draft.item
        let vault = try setUpVault(at: directory.appendingPathComponent("vault.nook"))
        var contents = try vaultContents(draft)
        contents.pending = [PendingSecret(valueID: item.fields[1].valueID, value: fixtureValue(4))]
        try vault.save(contents)
        XCTAssertEqual(try Rotation.pendingValue(try vault.load(), itemID: item.id), fixtureValue(4))
        XCTAssertEqual(Rotation.pendingItemIDs(try vault.load()), [item.id])

        let loaded = try vault.load()
        var form = RegisterForm.replacing(item, in: loaded, pending: Rotation.pending(loaded, itemID: item.id))
        form.insertPending()
        try vault.update { try $0.save(try form.build()) }
        let reloaded = try vault.load()
        XCTAssertEqual(reloaded.text(reloaded.item(id: item.id), "암호"), fixtureValue(4))
        XCTAssertEqual(try vault.load().pending, [])
        XCTAssertThrowsError(try Rotation.pendingValue(try vault.load(), itemID: item.id)) {
            XCTAssertEqual($0 as? Rotation.Failure, .noPending)
        }
    }
}

import XCTest
@testable import NookCore

/// 테스트용 파일 키 내용. PEM 모양의 더미 바이트이고, UTF-8 이 아닌 바이트도 넣어 바이트 그대로 다루는지 본다.
func dummyKeyFile(_ seed: Int = 11) -> Data {
    Data("-----BEGIN TEST KEY-----\n\(fixtureValue(seed))\n".utf8) + Data([0xFF, 0x00, 0xFE]) + Data("\n-----END TEST KEY-----\n".utf8)
}

/// 파일 키의 항목 모델 (#1479): 금고에 내용 바이트로 담고, 타이핑 · 복사하지 않는다. 이전 금고 본문과 호환된다.
final class FileKeyModelTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-filekey-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// 비밀 텍스트 키와 파일 키가 있는 항목.
    private func serverItem() -> ItemDraft {
        var draft = ItemDraft(item: VaultItem(environment: "prod", name: "server", destination: .none, fields: [],
                                              inputOrder: [.field(name: "password")]))
        draft.addText("password", fixtureValue(1))
        draft.addFile("KEY", contents: dummyKeyFile(), fileName: "server.pem")
        return draft
    }

    // 상황: #1479 · #1472 이전 앱이 저장한 금고 본문(칸 종류 · 파일 이름 · 메모 키가 없다)을 새 앱이 연다.
    // 기대: 칸은 텍스트로, 메모는 없음으로 읽힌다. 읽지 못하면 이전 금고의 모든 항목을 잃는다.
    func test_종류가_없는_이전_칸은_텍스트로_읽고_메모가_없는_이전_항목은_메모_없음으로_읽는다() throws {
        let body = """
        {"formatVersion":1,"pending":[],"items":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","environment":"dev","name":"콘솔",\
        "destination":{"none":{}},"fields":[{"name":"암호","value":"\(fixtureValue(1))","isSecret":true,"environmentName":"PASSWORD"}],\
        "inputOrder":[{"field":{"name":"암호"}}],"allowedCommands":[]}]}
        """
        let contents = try JSONDecoder().decode(VaultContents.self, from: Data(body.utf8))
        let item = try XCTUnwrap(contents.items.first)
        let field = try XCTUnwrap(try contents.resolvedFields(of: item).first)
        XCTAssertEqual(field.stored.kind, .text)
        XCTAssertNil(field.fileName)
        XCTAssertEqual(field.value, fixtureValue(1))
        XCTAssertNil(item.memo)
        XCTAssertEqual(try contents.typingSteps(for: item), [.text(fixtureValue(1))])
    }

    // 파일 키 · 메모는 금고 본문에 담겨 다시 열면 같은 바이트 · 같은 파일 이름이다. 경로는 담지 않는다.
    func test_파일_키는_내용_바이트와_원래_파일_이름으로_금고_본문에_남는다() throws {
        var draft = ItemDraft(item: VaultItem(environment: "", name: "server", destination: .none, fields: [],
                                              inputOrder: [], memo: "host: 10.0.0.1"))
        draft.addFile("KEY", contents: dummyKeyFile(), fileName: "server.pem")
        let encoded = try JSONEncoder().encode(try vaultContents(draft))
        let decoded = try JSONDecoder().decode(VaultContents.self, from: encoded)
        XCTAssertEqual(decoded.items, [draft.item])
        let field = try XCTUnwrap(try decoded.resolvedFields(of: decoded.items[0]).first)
        XCTAssertEqual(field.fileContents, dummyKeyFile())
        XCTAssertEqual(field.fileName, "server.pem")
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains(directory.path))
    }

    // 상황: 텍스트 키와 파일 키가 함께 있는 항목을 「입력」으로 입력하거나 조회 화면에서 필드 하나를 복사한다.
    // 기대: 파일 키는 입력 순서 · 복사 대상에 없다. 파일 내용을 앞 앱에 치거나 복사하면 키가 화면 · 기록에 남는다.
    func test_파일_키는_입력_순서와_복사_대상에서_빠진다() throws {
        var form = RegisterForm.new
        form.name = "server"
        form.renameField(at: 0, to: "user")
        form.fields[0].value = "dummy-user"
        try form.addFileKey(contents: dummyKeyFile(), fileName: "server.pem", source: directory.appendingPathComponent("server.pem"))
        form.addKey()
        form.renameField(at: 2, to: "otp")
        form.fields[2].value = fixtureValue(2)
        let draft = try form.build()
        let item = draft.item
        XCTAssertEqual(item.fields.map(\.name), ["user", "키2", "otp"])
        XCTAssertEqual(item.fields[1].purpose, .fileKey)
        XCTAssertEqual(item.inputOrder, [.field(name: "user"), .tab, .field(name: "otp")])

        let contents = try vaultContents(draft)
        XCTAssertEqual(ItemOverview.make(item, in: contents, at: Date()).fields.map(\.canCopy), [true, false, true])
        var typed = item
        typed.inputOrder = [.field(name: "키2")]
        XCTAssertThrowsError(try typed.validate()) { XCTAssertEqual($0 as? VaultItem.Rejection, .fileFieldInOrder) }
        // 글이 아닌 바이트가 든 키는 붙여 넣지 않는다 (#1544).
        XCTAssertThrowsError(try contents.typingSteps(for: typed)) { XCTAssertEqual($0 as? VaultItem.Rejection, .fileKeyNotText) }
    }

    // 상황: 키 파일 없이 암호 관리 도구 항목을 통째로 복사해 「붙여 넣기로 추가」한다. 앞뒤에 호스트 · 계정 메모 줄이 있고 줄 끝이 CRLF 다.
    // 기대: 키 블록만 파일 키로 담는다(#1544). 메모 줄까지 담으면 ssh 가 키로 읽지 못한다.
    func test_붙여_넣은_글에서_키_블록만_파일_키로_담는다() throws {
        let block = "-----BEGIN TEST KEY-----\n\(fixtureValue(4))\n\(fixtureValue(5))\n-----END TEST KEY-----\n"
        let pasted = "host-memo\tuser-memo\r\n  " + block.replacingOccurrences(of: "\n", with: "\r\n") + "trailing-memo"
        var form = RegisterForm.new
        form.name = "server"
        try form.addPastedFileKey(pasted)
        XCTAssertEqual(form.fields.count, 1)
        XCTAssertEqual(form.fields[0].fileContents, Data(block.utf8))
        XCTAssertEqual(form.fields[0].fileName, RegisterForm.pastedFileName)
        XCTAssertTrue(form.isNewlyPicked(at: 0))

        // 원본 파일이 없어 「원본 남음」 기억은 없다.
        let draft = try form.build()
        let contents = try vaultContents(draft)
        let stored = try XCTUnwrap(contents.item(id: draft.item.id))
        XCTAssertEqual(form.remainingOriginals(stored: stored, in: contents), [])
    }

    // 상황: 붙여 넣은 글에 키 블록이 없거나(END 가 잘림) 둘 이상이다(인증서 + 키).
    // 기대: 담지 않는다. 어느 블록이 키인지 고르면 엉뚱한 블록이 키가 된다.
    func test_키_블록이_없거나_둘_이상이면_담지_않는다() {
        let one = "-----BEGIN TEST KEY-----\n\(fixtureValue(6))\n-----END TEST KEY-----\n"
        for text in ["", fixtureValue(7), "-----BEGIN TEST KEY-----\n\(fixtureValue(6))\n", one + one,
                     "-----BEGIN TEST KEY-----\n-----END TEST KEY-----\n"] {
            var form = RegisterForm.new
            XCTAssertThrowsError(try form.addPastedFileKey(text)) { XCTAssertEqual($0 as? RegisterForm.FileKeyRejection, .noKeyBlock) }
        }
    }

    // 새 항목의 빈 첫 줄에 파일 키를 더하면 그 줄을 바꿔 끼워 빈 줄이 남지 않는다. 값이 있는 줄은 남긴다 (#1479).
    func test_빈_텍스트_줄은_파일_키로_바꿔_끼운다() throws {
        var form = RegisterForm.new
        form.name = "server"
        try form.addFileKey(contents: dummyKeyFile(), fileName: "server.pem", source: directory.appendingPathComponent("server.pem"))
        XCTAssertEqual(form.fields.count, 1)
        XCTAssertTrue(form.fields[0].isFile)

        var kept = RegisterForm.new
        kept.fields[0].value = "dummy-user"
        try kept.addFileKey(contents: dummyKeyFile(), fileName: "server.pem", source: directory.appendingPathComponent("server.pem"))
        XCTAssertEqual(kept.fields.count, 2)
        XCTAssertFalse(kept.fields[0].isFile)
    }

    // 파일 키는 키 파일(PEM)만 담는다. 큰 파일은 금고와 백업 사본을 함께 불려 거부한다. 상한까지는 받는다.
    func test_상한보다_큰_파일은_파일_키로_더하지_않는다() throws {
        var form = RegisterForm.new
        let source = directory.appendingPathComponent("big")
        XCTAssertThrowsError(try form.addFileKey(contents: Data(count: RegisterForm.fileKeyLimit + 1), fileName: "big", source: source)) {
            XCTAssertEqual($0 as? RegisterForm.FileKeyRejection, .tooLarge)
        }
        XCTAssertEqual(form.fields.count, 1)
        XCTAssertNoThrow(try form.addFileKey(contents: Data(count: RegisterForm.fileKeyLimit), fileName: "big", source: source))
        XCTAssertEqual(RegisterForm.fileKeyLimit, 64 * 1024)
    }

    // 상황: 파일 키가 있는 항목을 수정으로 열어 다른 값만 고쳐 저장한다(원본 파일은 이미 지웠다).
    // 기대: 파일 키는 그대로 저장된다. 비밀 텍스트 키처럼 비우면 원본 없이 키를 잃는다.
    func test_수정으로_열어_다시_고르지_않으면_파일_키는_그대로_저장된다() throws {
        let original = serverItem()
        let item = original.item
        let contents = try vaultContents(original)
        var form = RegisterForm.replacing(item, in: contents)
        XCTAssertEqual(form.fields[0].value, "")
        XCTAssertFalse(form.isNewlyPicked(at: 1))
        form.fields[0].value = fixtureValue(2)
        let saved = try form.build()
        XCTAssertEqual(saved.item.fields[1], item.fields[1])
        XCTAssertEqual(saved.stored("KEY", in: contents)?.fileContents, dummyKeyFile())
    }

    // 상황: 파일 키 두 개를 골랐다가 하나는 줄을 지우고 저장한다.
    // 기대: 저장하면 금고에 같은 바이트로 들어간 파일만 「원본 남음」으로 기억하고, 원본을 지울지는 아직 묻지 않는다.
    // 저장만으로는 키가 동작하는지 모른다. 이때 지우면 잘못 담긴 키를 되돌릴 길이 없다. 금고에 없는 파일을 기억하면 키를 잃는 지우기로 이어진다.
    func test_저장하면_원본을_지울지_묻지_않고_금고에_담긴_파일만_원본_남음으로_기억한다() throws {
        let source = directory.appendingPathComponent("server.pem")
        let removed = directory.appendingPathComponent("removed.pem")
        var form = RegisterForm.new
        form.name = "server"
        form.fields[0].value = fixtureValue(1)
        try form.addFileKey(contents: dummyKeyFile(1), fileName: "server.pem", source: source)
        try form.addFileKey(contents: dummyKeyFile(2), fileName: "removed.pem", source: removed)
        form.renameField(at: 1, to: "KEY")
        XCTAssertTrue(form.isNewlyPicked(at: 1))
        form.removeField(at: 2)
        let draft = try form.build()
        let stored = draft.item
        let contents = try vaultContents(draft)
        let originals = RemainingOriginals(url: directory.appendingPathComponent("remaining.json"))
        try originals.replace(itemID: stored.id, with: form.remainingOriginals(stored: stored, in: contents))

        XCTAssertEqual(originals.all(), [RemainingOriginal(itemID: stored.id, fieldName: "KEY", fileName: "server.pem", path: source.path)])
        let other = try webItem()
        XCTAssertEqual(form.remainingOriginals(stored: other.item, in: try vaultContents(other)), [])
        XCTAssertTrue(RegisterForm.replacing(stored, in: contents, originals: originals.all()).originalRemains(at: 1))
        XCTAssertFalse(RegisterForm.replacing(stored, in: contents).originalRemains(at: 1))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(contents), as: UTF8.self).contains(source.path))
    }

    // 상황: 「원본 남음」 파일 키가 있는 항목을 수정으로 열어 키 이름을 바꾸거나 다른 키만 고쳐 저장한다.
    // 기대: 기억이 바뀐 이름을 따라가 남는다. 줄을 지우면 기억도 빠진다. 이름 하나 바꿨다고 원본을 지울 기회가 사라지면 평문 키가 계속 남는다.
    func test_수정으로_이름을_바꿔도_원본_남음이_따라가고_줄을_지우면_빠진다() throws {
        let original = serverItem()
        let item = original.item
        let contents = try vaultContents(original)
        let remembered = [RemainingOriginal(itemID: item.id, fieldName: "KEY", fileName: "server.pem",
                                            path: directory.appendingPathComponent("server.pem").path)]
        var renamed = RegisterForm.replacing(item, in: contents, originals: remembered)
        renamed.renameField(at: 1, to: "SSH_KEY")
        XCTAssertTrue(renamed.originalRemains(at: 1))
        var afterRename = contents
        let renamedDraft = try renamed.build()
        try afterRename.save(renamedDraft)
        XCTAssertEqual(renamed.remainingOriginals(stored: renamedDraft.item, in: afterRename).map(\.fieldName), ["SSH_KEY"])

        var dropped = RegisterForm.replacing(item, in: contents, originals: remembered)
        dropped.removeField(at: 1)
        var afterDrop = contents
        let droppedDraft = try dropped.build()
        try afterDrop.save(droppedDraft)
        XCTAssertEqual(dropped.remainingOriginals(stored: droppedDraft.item, in: afterDrop), [])
    }

    // 상황: 첫 실행이 성공해 원본을 지울지 묻는다.
    // 기대: 「남기기」면 아무것도 지우지 않고, 「지우기」면 원본이 실행에 쓴 금고 값과 같은 바이트일 때만 그 경로 하나를 지운다.
    // 원본이 바뀌었거나 없으면 지우지 않는다. 금고에 없는 내용을 지우면 그 키를 잃는다.
    func test_원본은_지우기를_고르고_금고_값과_같은_바이트일_때만_그_경로를_지운다() throws {
        let source = directory.appendingPathComponent("server.pem")
        let neighbor = directory.appendingPathComponent("other.pem")
        try dummyKeyFile().write(to: source)
        try dummyKeyFile(3).write(to: neighbor)
        var draft = ItemDraft(item: VaultItem(environment: "prod", name: "server", destination: .none, fields: [], inputOrder: []))
        draft.addFile("KEY", contents: dummyKeyFile(), fileName: "server.pem")
        let item = draft.item
        let contents = try vaultContents(draft)
        let originals = RemainingOriginals(url: directory.appendingPathComponent("remaining.json"))
        try originals.replace(itemID: item.id, with: [RemainingOriginal(itemID: item.id, fieldName: "KEY",
                                                                        fileName: "server.pem", path: source.path)])
        let offer = try XCTUnwrap(originals.offers(afterRunOf: item, fields: try contents.resolvedFields(of: item)).first)
        var removedPaths: [URL] = []
        let remover: (URL) throws -> Void = { removedPaths.append($0); try FileManager.default.removeItem(at: $0) }

        XCTAssertEqual(try RemainingOriginals.apply(.keep, to: offer, remove: remover), .kept)
        XCTAssertEqual(removedPaths, [])

        try Data("changed".utf8).write(to: source)
        XCTAssertEqual(try RemainingOriginals.apply(.remove, to: offer, remove: remover), .changed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))

        try dummyKeyFile().write(to: source)
        XCTAssertEqual(try RemainingOriginals.apply(.remove, to: offer, remove: remover), .removed)
        XCTAssertEqual(removedPaths, [source])
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: neighbor.path))

        XCTAssertEqual(try RemainingOriginals.apply(.remove, to: offer, remove: remover), .changed)
        XCTAssertEqual(removedPaths, [source])
    }

    // 상황: 파일 키 항목을 저장한 뒤 기기를 잃고, 새 기기에서 백업 사본과 복구 코드로 금고를 되살린다.
    // 기대: 파일 키가 같은 바이트로 돌아온다. 파일 키는 금고 파일 안에 있어 백업 사본에 따로 넣지 않아도 들어간다.
    func test_파일_키_항목은_백업_사본에_들어가_복구하면_같은_바이트다() throws {
        let backupFolder = directory.appendingPathComponent("backup", isDirectory: true)
        try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: true)
        let lock = VaultLock(store: FakeEnclave())
        let vault = VaultFile(url: directory.appendingPathComponent("old/vault.nook"), keySource: lock,
                              backup: VaultBackup { backupFolder })
        let newVault = try lock.prepareNewVault()
        try lock.create(vault, newVault)
        var draft = ItemDraft(item: VaultItem(environment: "", name: "server", destination: .none, fields: [], inputOrder: []))
        draft.addFile("KEY", contents: dummyKeyFile(), fileName: "server.pem")
        let item = draft.item
        try vault.update { try $0.save(draft) }
        XCTAssertEqual(vault.lastBackup, .copied)
        let copy = backupFolder.appendingPathComponent(try XCTUnwrap(VaultBackup.fileName(for: try vault.read())))

        let newLock = VaultLock(store: FakeEnclave())
        let restored = VaultFile(url: directory.appendingPathComponent("new/vault.nook"), keySource: newLock)
        try newLock.restore(restored, backup: try Data(contentsOf: copy), code: newVault.recoveryCode)
        let loaded = try restored.load()
        let field = try XCTUnwrap(try loaded.resolvedFields(of: try XCTUnwrap(loaded.item(id: item.id))).first)
        XCTAssertEqual(field.fileContents, dummyKeyFile())
        XCTAssertEqual(field.fileName, "server.pem")
    }
}

/// 파일 키를 실행 동안만 꺼내는 자리 (#1479).
final class RunKeyFilesTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("nook-run-test-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func mode(_ path: String) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
    }

    private var fields: [ResolvedField] {
        let token = VaultValue.text(fixtureValue(1), isSecret: true)
        let key = VaultValue.file(contents: dummyKeyFile(), fileName: "../server.pem")
        return [ResolvedField(field: .init(name: "token", purpose: .password, valueID: token.id), stored: token),
                ResolvedField(field: .init(name: "KEY", purpose: .fileKey, valueID: key.id), stored: key)]
    }

    // 상황: 같은 맥의 다른 사용자 · 프로세스가 임시 디렉토리를 훑는다.
    // 기대: 디렉토리는 0700, 파일은 0600 이고 내용은 키 바이트 그대로다. 넓으면 다른 사용자가 키를 읽는다.
    // 지우면 실행 디렉토리가 남지 않는다. 남으면 평문 키가 디스크에 계속 있다.
    func test_실행마다_0700_디렉토리에_0600_파일로_꺼내고_지우면_남지_않는다() throws {
        let staged = try RunKeyFiles(root: root).stage(fields)
        let path = try XCTUnwrap(staged.paths["KEY"])
        let directory = try XCTUnwrap(staged.directory)
        XCTAssertEqual(staged.paths.count, 1)
        XCTAssertEqual(try mode(root.path), 0o700)
        XCTAssertEqual(try mode(directory.path), 0o700)
        XCTAssertEqual(try mode(path), 0o600)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), dummyKeyFile())
        XCTAssertEqual(URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL, directory.standardizedFileURL)

        staged.remove()
        staged.remove()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    // 파일 키가 없는 항목의 실행은 디스크에 아무것도 만들지 않는다.
    func test_파일_키가_없으면_디렉토리를_만들지_않는다() throws {
        let staged = try RunKeyFiles(root: root).stage(Array(fields.prefix(1)))
        XCTAssertNil(staged.directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    // 상황: 앱이 실행 중 강제 종료돼 임시 파일이 남았다. 기대: 다음 앱 시작에서 지운다.
    func test_앱_시작_때_남은_임시_디렉토리를_지운다() throws {
        let keyFiles = RunKeyFiles(root: root)
        let leftover = try keyFiles.stage(fields)
        XCTAssertNotNil(leftover.directory)
        keyFiles.removeLeftovers()
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
}

/// 파일 키 항목의 에이전트 요청 (#1479): SSH 어댑터가 실행 동안만 임시 파일로 꺼내고, 끝나면(실패 · 중단 포함) 지운다.
/// 「원본 남음」 파일 키는 그 키로 요청이 성공한 뒤에만 원본을 지울지 묻는다.
final class AgentFileKeyTests: XCTestCase {
    private let clock = TestClock()
    private var directory: URL!
    private var root: URL!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("nook-agent-file-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        directory = URL(fileURLWithPath: realPath(base.path))
        root = directory.appendingPathComponent("run", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// 시작하는 순간 임시 파일의 상태를 본다. 끝내기는 테스트가 정한다.
    private final class ObservingRunner: CommandRunning {
        var launch: CommandLaunch?
        var keyPath: String?
        var failure: Error?
        var finish: ((Int32) -> Void)?

        func start(_ launch: CommandLaunch, output: @escaping (AgentOutputStream, Data) -> Void,
                   completion: @escaping (Int32) -> Void) throws -> CommandHandle {
            if let failure { throw failure }
            self.launch = launch
            if let index = launch.arguments.firstIndex(of: "-i"), launch.arguments.indices.contains(index + 1) {
                keyPath = launch.arguments[index + 1]
            }
            finish = completion
            return FakeRunner.Handle()
        }
    }

    private func item() -> ItemDraft {
        var draft = ItemDraft(item: VaultItem(environment: "prod", name: "server", destination: .none, fields: [], inputOrder: []))
        draft.addFile("KEY", contents: dummyKeyFile(), fileName: "server.pem")
        draft.addText("주소", "server.example.com", isSecret: false, purpose: .address)
        return draft
    }

    private func service(_ item: ItemDraft, runner: CommandRunning, events: RecordedEvents = RecordedEvents()) -> AgentService {
        let verifier = FakeVerifier()
        return AgentService(vault: FakeAgentVault(contents: try! vaultContents(item), isOpen: true),
                            port: AdapterPort(adapters: [SSHAdapter(runner: runner, keyFiles: RunKeyFiles(root: root))],
                                              verifier: verifier, schedule: { $0() }),
                            events: events, originals: originals, now: { [clock] in clock.now })
    }

    private var originals: RemainingOriginals {
        RemainingOriginals(url: directory.appendingPathComponent("remaining.json"))
    }

    /// item 의 파일 키 KEY 를 「원본 남음」으로 기억한다.
    private func rememberOriginal(of draft: ItemDraft, fieldName: String = "KEY", fileName: String = "server.pem") throws {
        let item = draft.item
        let entry = RemainingOriginal(itemID: item.id, fieldName: fieldName, fileName: fileName,
                                      path: directory.appendingPathComponent(fileName).path)
        try originals.replace(itemID: item.id, with: originals.entries(itemID: item.id) + [entry])
    }

    @discardableResult
    private func connect(_ service: AgentService, _ action: String = "exec",
                         completion: @escaping (Result<Int32, AgentService.Denial>) -> Void = { _ in }) -> CommandHandle? {
        service.connect(AgentConnectRequest(item: "prod/server", action: action, arguments: ["--", "uptime"], workingDirectory: directory.path),
                        callerPID: 1, output: { _, _ in }, completion: completion)
    }

    private var leftovers: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
    }

    // 상황: 「원본 남음」 파일 키가 있는 항목으로 에이전트가 SSH 요청을 보내 종료 코드 0 으로 끝난다.
    // 기대: 그 요청 뒤에 한 번, 그 파일 키와 「어댑터 동작」으로 원본을 지울지 물을 대상이 생긴다. 끝나기 전에는 없다.
    // 동작을 본 뒤에야 원본을 지워도 되는지 사람이 판단할 수 있다.
    func test_원본_남음_파일_키로_요청이_성공한_뒤에만_원본을_지울지_묻는다() throws {
        let item = item()
        try rememberOriginal(of: item)
        let runner = ObservingRunner()
        let events = RecordedEvents()
        connect(service(item, runner: runner, events: events))
        XCTAssertTrue(events.worked.isEmpty)
        runner.finish?(0)
        XCTAssertEqual(events.worked.count, 1)
        XCTAssertEqual(events.worked.first?.command, "ssh exec")
        XCTAssertEqual(events.worked.first?.offers.map(\.original.fileName), ["server.pem"])
    }

    // 상황: 요청이 실패 코드로 끝나거나, 위임이 꺼져 거부되거나, 에이전트가 끊어 중단된다(중단된 요청이 0 으로 끝나도).
    // 기대: 묻지 않고 「원본 남음」 기억은 그대로다. 동작을 확인하지 못한 키의 원본을 지우자고 하면 되돌릴 길 없이 키를 잃을 수 있다.
    func test_실패_거부_중단_뒤에는_묻지_않고_원본_남음이_남는다() throws {
        let item = item()
        try rememberOriginal(of: item)
        let events = RecordedEvents()

        let failed = ObservingRunner()
        connect(service(item, runner: failed, events: events))
        failed.finish?(1)

        let refused = ObservingRunner()
        var denial: AgentService.Denial?
        connect(service(item, runner: refused, events: events), "exec-write") { if case .failure(let reason) = $0 { denial = reason } }
        XCTAssertEqual(denial?.code, .writeNotDelegated)
        XCTAssertNil(refused.launch)

        let interrupted = ObservingRunner()
        let handle = connect(service(item, runner: interrupted, events: events))
        handle?.terminate()
        interrupted.finish?(0)

        XCTAssertTrue(events.worked.isEmpty)
        XCTAssertEqual(originals.entries(itemID: item.item.id).map(\.fieldName), ["KEY"])
    }

    // 상황: 첫 성공 뒤 사람이 「남기기」(또는 「지우기」)를 골라 기억을 지웠고, 같은 항목으로 다시 성공한다.
    // 기대: 다시 묻지 않는다. 성공할 때마다 같은 확인 창이 뜨면 사람은 내용을 읽지 않고 누르게 된다.
    func test_남기기를_고른_뒤에는_다시_성공해도_묻지_않는다() throws {
        let item = item()
        try rememberOriginal(of: item)
        let events = RecordedEvents()
        let first = ObservingRunner()
        connect(service(item, runner: first, events: events))
        first.finish?(0)
        let offers = try XCTUnwrap(events.worked.first?.offers)
        XCTAssertEqual(try RemainingOriginals.apply(.keep, to: offers[0], remove: { _ in XCTFail("지우면 안 된다") }), .kept)
        try originals.forget(offers.map(\.original))

        let second = ObservingRunner()
        connect(service(item, runner: second, events: events))
        second.finish?(0)
        XCTAssertEqual(events.worked.count, 1)
        XCTAssertEqual(originals.all(), [])
    }

    // 상황: SSH 요청이 실패 코드로 끝나거나, ssh 를 띄우지 못하거나, 에이전트가 끊어 중단된다.
    // 기대: 실행 동안만 있던 0600 임시 파일이 어느 길로 끝나도 남지 않는다. 남으면 평문 키가 디스크에 계속 있다.
    func test_실패_시작_실패_중단_어느_길로_끝나도_임시_파일이_남지_않는다() throws {
        let item = item()
        for code in [Int32(1), 128 + SIGTERM] {
            let runner = ObservingRunner()
            let handle = connect(service(item, runner: runner))
            let path = try XCTUnwrap(runner.keyPath)
            XCTAssertTrue(path.hasPrefix(root.path))
            XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: path))[.posixPermissions] as? Int, 0o600)
            if code != 1 { handle?.terminate() }
            runner.finish?(code)
            XCTAssertFalse(FileManager.default.fileExists(atPath: path))
            XCTAssertEqual(leftovers, [])
        }
        let broken = ObservingRunner()
        broken.failure = CocoaError(.fileNoSuchFile)
        var denied: AgentService.Denial?
        connect(service(item, runner: broken)) { if case .failure(let denial) = $0 { denied = denial } }
        XCTAssertEqual(denied?.code, .launchFailed)
        XCTAssertEqual(leftovers, [])
    }
}

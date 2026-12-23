import CryptoKit
import XCTest
@testable import NookCore

/// 설계 시나리오 (docs/design/secrets.md 「유저 플로우」 · 「시나리오 확인」, #1514). 테스트 이름의 번호는 설계의 종료 · 계속 지점 번호다.
/// 동작 하나가 아니라 사람이 이어서 하는 순서를 본다. 동작마다 금고 파일을 다시 읽고 써서, 앞 동작이 남긴 상태에서 다음 동작이 되는지 본다.
/// 실패 메시지에 값을 싣지 않는다.
final class ScenarioTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-scenario-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// 지금 형식과 이전 형식 금고 파일로 같은 시나리오를 한 번씩 실행한다. 이전 형식은 첫 저장까지 파일에 그대로 남아,
    /// 열 때마다 옮겨 읽는다. 그 사이 값 식별자가 달라지면 고친 항목을 저장하지 못한다 (#1509).
    private func everyVault(_ scenario: (ScenarioApp) throws -> Void) throws {
        for format in ScenarioApp.Format.allCases {
            try XCTContext.runActivity(named: "금고 \(format)") { _ in
                try scenario(try ScenarioApp(format, at: directory.appendingPathComponent("\(format).nook")))
            }
        }
    }

    // MARK: 1. 입력

    private let own = AppIdentity(pid: 100, bundleID: "io.github.idean3885.nook")
    private let browser = AppIdentity(pid: 200, bundleID: "com.example.browser")

    // 상황: 금고가 잠긴 채 금고 윈도우를 열고, Touch ID 를 취소했다가 다시 연다.
    // 기대: 취소하면 잠긴 채이고 다음 시도는 된다. 취소 한 번에 막히면 앱을 다시 띄워야 한다.
    func test_시나리오_1_1_Touch_ID_를_취소해도_다시_열_수_있다() throws {
        try everyVault { app in
            app.enclave.failure = .cancelled
            XCTAssertThrowsError(try app.vault.load())
            XCTAssertEqual(app.lock.state, .locked)
            app.enclave.failure = nil
            XCTAssertEqual(try app.vault.load().visibleItems.count, 3)
        }
    }

    // 상황: 로그인 화면의 아이디 입력란에 커서를 두고 단축키 → 항목 줄 「입력」.
    // 기대: 아이디 · 암호가 각자 입력란에 들어간다. 순서나 값이 어긋나면 암호가 보이는 입력란에 찍힌다.
    func test_시나리오_1_2_값이_각자_입력란에_들어간다() throws {
        try everyVault { app in
            let contents = try app.vault.load()
            let item = try app.item(app.web)
            XCTAssertEqual(InputButton.of(item), .enabled)
            XCTAssertEqual(InputDecision.decide(remembered: browser, current: browser, own: own), .type)
            let screen = LoginScreen(tabMoves: true)
            XCTAssertEqual(screen.receive(try contents.typingSteps(for: item)), .typed)
            XCTAssertTrue(screen.fields == ["dummy-user", fixtureValue(1)], "값이 각자 입력란에 들어가지 않았다")
        }
    }

    // 상황: 웹 로그인 화면의 아이디와 비밀번호 사이에 버튼이 있고, 커서는 비밀번호 입력란에 있다.
    // 기대: 아이디 · 암호가 각자 입력란에 들어간다. 커서부터 치면 아이디가 비밀번호 입력란에 들어간다.
    func test_시나리오_1_5_웹_로그인_화면은_커서와_관계없이_한_번에_넣는다() throws {
        try everyVault { app in
            let contents = try app.vault.load()
            let item = try app.item(app.web)
            let login = try XCTUnwrap(LoginFill.credentials(of: item, fields: try contents.resolvedFields(of: item)))
            let plan = try XCTUnwrap(LoginFill.plan([
                LoginFill.Field(element: 0, kind: .text, isFocused: false, frame: CGRect(x: 0, y: 0, width: 200, height: 40)),
                LoginFill.Field(element: 1, kind: .secure, isFocused: true, frame: CGRect(x: 0, y: 50, width: 200, height: 40)),
            ]))
            var screen = ["", ""]
            screen[try XCTUnwrap(plan.account)] = login.account
            screen[try XCTUnwrap(plan.password)] = login.password
            XCTAssertTrue(screen == ["dummy-user", fixtureValue(1)], "값이 각자 입력란에 들어가지 않았다")
        }
    }

    // 상황: 같은 로그인 화면인데 그 앱이 Tab 을 처리하지 못한다.
    // 기대: 첫 값만 남고 멈추고 알린다. 이어서 치면 아이디 입력란에 암호가 들어간다.
    func test_시나리오_1_3_커서가_가지_않으면_남은_값을_치지_않는다() throws {
        try everyVault { app in
            let screen = LoginScreen(tabMoves: false)
            XCTAssertEqual(screen.receive(try app.vault.load().typingSteps(for: try app.item(app.web))), .focusStuck)
            XCTAssertTrue(screen.fields == ["dummy-user", ""], "멈춘 뒤에도 값을 쳤다")
            XCTAssertEqual(InputDecision.focusStuck.notice()?.title, "입력을 멈췄습니다.")
        }
    }

    // 상황: 「입력」을 누른 사이 메신저가 앞으로 왔다.
    // 기대: 치지 않고 알린다. 치면 암호가 대화에 들어간다.
    func test_시나리오_1_4_앞_앱이_바뀌면_치지_않고_알린다() {
        let decision = InputDecision.decide(remembered: browser, current: AppIdentity(pid: 300, bundleID: "com.example.chat"), own: own)
        XCTAssertEqual(decision, .frontAppChanged)
        XCTAssertEqual(decision.notice()?.title, "입력하지 않았습니다.")
    }

    // MARK: 2. 복사

    // 상황: 파일 키를 더한 항목의 조회 화면을 연다.
    // 기대: 파일 키 줄에는 「복사」가 없다. 키 내용이 클립보드에 남으면 안 된다.
    func test_시나리오_2_1_파일_키는_복사하지_않는다() throws {
        try everyVault { app in
            try app.edit(app.api) { form in
                try form.addFileKey(contents: dummyKeyFile(), fileName: "k.pem", source: URL(fileURLWithPath: "/tmp/k.pem"))
                form.renameField(at: form.fields.count - 1, to: "KEY")
            }
            let overview = try app.open(app.api)
            XCTAssertEqual(overview.fields.first { $0.name == "KEY" }?.canCopy, false)
        }
    }

    // 상황: 조회 화면에서 암호를 복사한다.
    // 기대: 화면에는 값이 없고, 복사할 값은 그 필드의 값이다.
    func test_시나리오_2_2_텍스트_필드의_값을_복사한다() throws {
        try everyVault { app in
            let overview = try app.open(app.web)
            XCTAssertEqual(overview.fields.map(\.canCopy), [true, true])
            XCTAssertFalse("\(overview)".contains(fixtureValue(1)), "조회 화면에 값이 있다")
            XCTAssertTrue(try app.text(app.web, "암호") == fixtureValue(1), "복사할 값이 다르다")
        }
    }

    // MARK: 3. 참조 추가

    // 상황: 같은 항목의 편집 화면이 열린 채 「참조 추가」를 누른다. 다른 항목이면 연다.
    // 기대: 함께 열지 않는다. 편집 저장이 항목 전체를 덮어써 참조 추가로 더한 필드를 지운다.
    func test_시나리오_3_1_같은_항목의_편집_화면과_함께_열지_않는다() {
        let item = UUID()
        XCTAssertTrue(SameItemWindows.conflicts(open: item, requested: item))
        XCTAssertFalse(SameItemWindows.conflicts(open: UUID(), requested: item))
        XCTAssertFalse(SameItemWindows.conflicts(open: nil, requested: item))
    }

    // 상황: 금고가 잠긴 뒤 「참조 추가」를 누르고 Touch ID 를 취소한다.
    // 기대: 항목 목록을 읽지 못하고 파일도 그대로다.
    func test_시나리오_3_2_잠긴_금고에서_취소하면_참조_추가를_열지_않는다() throws {
        try everyVault { app in
            let before = try app.fileBytes()
            app.enclave.failure = .cancelled
            XCTAssertThrowsError(try app.addReferences(to: app.api, from: [(app.appKey, ["appkey"])]))
            XCTAssertEqual(try app.fileBytes(), before)
        }
    }

    // 상황: 앱키를 연결한 API 항목에서 같은 앱키를 다시 체크한다.
    // 기대: 담지 않고 이 항목의 어느 필드인지 알린다.
    func test_시나리오_3_3_이미_있는_값은_담지_않고_알린다() throws {
        try everyVault { app in
            try app.addReferences(to: app.api, from: [(app.appKey, ["appkey"])])
            let contents = try app.vault.load()
            var board = ReferenceBoard(itemID: app.api)
            board.selectItem(app.appKey)
            let target = try XCTUnwrap(contents.item(id: app.api))
            let duplicate = try XCTUnwrap(board.toggleField(contents.referenceFields(of: app.appKey, for: app.api)[0], in: target))
            XCTAssertEqual(ExistingValueNotice.duplicate(ValuePath.of(target, field: duplicate)), "이미 있는 값입니다: dev/API › appkey")
            XCTAssertEqual(board.rows, [])
        }
    }

    // 상황: 두 줄을 담고 한 줄의 이름을 이미 있는 이름으로 고쳐 저장했다가, 이름을 바꿔 다시 저장한다.
    // 기대: 처음에는 하나도 저장되지 않고, 고치면 모두 저장된다. 일부만 들어가면 두 번째 저장이 이미 있는 값으로 막힌다.
    func test_시나리오_3_4_한_줄이라도_안_되면_그대로이고_고쳐서_다시_저장한다() throws {
        try everyVault { app in
            let contents = try app.vault.load()
            var board = ReferenceBoard(itemID: app.api)
            board.selectItem(app.web)
            for choice in contents.referenceFields(of: app.web, for: app.api) {
                XCTAssertNil(board.toggleField(choice, in: contents.item(id: app.api)))
            }
            board.setFieldName("secret", of: board.rows[1].id)
            XCTAssertThrowsError(try app.vault.update { try $0.addReferences(board.additions()) })
            XCTAssertEqual(try app.item(app.api).fields.map(\.name), ["secret"])

            board.setFieldName("로그인 암호", of: board.rows[1].id)
            try app.vault.update { try $0.addReferences(board.additions()) }
            XCTAssertEqual(try app.item(app.api).fields.map(\.name), ["secret", "아이디", "로그인 암호"])
        }
    }

    // 상황: API 항목에 다른 두 항목의 필드를 한 번에 담아 저장하고, 원래 항목에서 앱키를 바꾼다.
    // 기대: 모두 필드가 되고 바꾼 값이 두 항목에 반영된다.
    func test_시나리오_3_5_담은_줄이_모두_저장되고_값_변경이_함께_반영된다() throws {
        try everyVault { app in
            try app.addReferences(to: app.api, from: [(app.appKey, ["appkey"]), (app.web, ["아이디", "암호"])])
            XCTAssertEqual(try app.item(app.api).fields.map(\.name), ["secret", "appkey", "아이디", "암호"])
            XCTAssertEqual(try app.open(app.api).fields[1].reference, "함께 바뀌는 곳: dev/앱키 › appkey")

            try app.edit(app.appKey) { $0.fields[0].value = fixtureValue(9) }
            XCTAssertTrue(try app.text(app.api, "appkey") == fixtureValue(9), "연결한 항목에 새 값이 없다")
        }
    }

    // 상황: 맥에 지문을 추가한 뒤 「참조 추가」를 누른다.
    // 기대: 지문으로 열리지 않고 복구 코드가 필요한 상태가 되며 파일은 그대로다. 다음 진입은 Touch ID 를 헛되이 묻지 않는다.
    func test_시나리오_3_7_지문이_바뀌면_참조_추가를_열지_않고_복구로_보낸다() throws {
        try everyVault { app in
            try self.checkRecovery(app) { _ = try app.addReferences(to: app.api, from: [(app.appKey, ["appkey"])]) }
        }
    }

    private func checkRecovery(_ app: ScenarioApp, entering: () throws -> Void) throws {
        let before = try app.fileBytes()
        var sentToRecovery = false
        app.lock.onNeedsRecovery = { sentToRecovery = true }
        app.enclave.invalidateAll()
        XCTAssertThrowsError(try entering()) { XCTAssertEqual($0 as? EnclaveFailure, .invalidated) }
        XCTAssertTrue(sentToRecovery, "복구 코드 화면으로 보내지 않았다")
        XCTAssertEqual(EditorOpening.decide(app.lock.state), .recoveryNeeded)
        XCTAssertEqual(try app.fileBytes(), before)
    }

    // MARK: 4. 수정

    // 상황: 금고가 잠긴 뒤 「수정」을 누르고 Touch ID 를 취소한다.
    // 기대: Touch ID 를 받아야 열리고, 취소하면 편집 화면을 채우지 못한다.
    func test_시나리오_4_1_잠긴_금고에서_취소하면_편집_화면을_열지_않는다() throws {
        try everyVault { app in
            XCTAssertEqual(EditorOpening.decide(app.lock.state), .touchID)
            app.enclave.failure = .cancelled
            var opened = false
            XCTAssertThrowsError(try app.edit(app.web) { _ in opened = true })
            XCTAssertFalse(opened, "취소했는데 편집 화면을 채웠다")
        }
    }

    // 상황: 편집 화면에서 이름을 비우고 저장한다.
    // 기대: 저장하지 않고 항목은 그대로다.
    func test_시나리오_4_2_올바르지_않은_내용은_저장하지_않는다() throws {
        try everyVault { app in
            let before = try app.item(app.web)
            XCTAssertThrowsError(try app.edit(app.web) { $0.name = " " }) {
                XCTAssertEqual($0 as? VaultItem.Rejection, .emptyName)
            }
            XCTAssertEqual(try app.item(app.web), before)
        }
    }

    // 상황: 편집하는 사이 15분이 지나 금고가 잠겼고, 저장할 때 뜬 Touch ID 를 취소한 뒤 다시 저장한다.
    // 기대: 취소하면 파일이 그대로이고, 같은 편집 화면에서 다시 저장할 수 있다.
    func test_시나리오_4_3_저장할_때_취소하면_그대로이고_다시_저장할_수_있다() throws {
        try everyVault { app in
            let contents = try app.vault.load()
            var form = RegisterForm.replacing(try XCTUnwrap(contents.item(id: app.web)), in: contents)
            form.fields[1].value = fixtureValue(9)
            let before = try app.fileBytes()

            app.clock.advance(15 * 60)
            app.enclave.failure = .cancelled
            XCTAssertThrowsError(try app.save(form))
            XCTAssertEqual(try app.fileBytes(), before)

            app.enclave.failure = nil
            try app.save(form)
            XCTAssertTrue(try app.text(app.web, "암호") == fixtureValue(9), "다시 저장한 값이 없다")
        }
    }

    // 상황: 그 항목만 쓰던 필드 줄을 지우고 저장했다가, 확인에서 취소한다.
    // 기대: 「항목 › 필드」로 묻고, 취소하면 파일이 그대로다.
    func test_시나리오_4_4_마지막_참조_확인을_취소하면_그대로다() throws {
        try everyVault { app in
            let before = try app.fileBytes()
            app.answer = false
            XCTAssertFalse(try app.edit(app.web) { $0.removeField(at: 1) })
            XCTAssertEqual(app.asked, ["더 쓰는 곳이 없는 값 1개가 함께 지워집니다: dev/콘솔 › 암호"])
            XCTAssertEqual(try app.fileBytes(), before)
        }
    }

    // 상황: 같은 항목을 세 번 이어서 고친다: 메모만 → 용도만 → 다른 항목과 같은 암호로.
    // 기대: 매번 저장되고, 고치지 않은 값 · 입력 순서는 그대로다. 마지막에도 같은 내용의 다른 값과 묶이지 않는다 (#1552).
    // 개편하면서 「고치지 않은 값을 저장하지 못하는」 결함이 실제로 있었다 (#1509).
    func test_시나리오_4_5_이어서_고쳐도_고친_것만_바뀐다() throws {
        try everyVault { app in
            let order = try app.item(app.web).inputOrder
            XCTAssertTrue(try app.edit(app.web) { $0.memo = "메모" })
            XCTAssertTrue(try app.edit(app.web) { $0.fields[0].purpose = .general })
            XCTAssertTrue(try app.text(app.web, "암호") == fixtureValue(1), "고치지 않은 값이 바뀌었다")
            let item = try app.item(app.web)
            XCTAssertEqual(item.memo, "메모")
            XCTAssertEqual(item.fields[0].purpose, .general)
            XCTAssertEqual(item.inputOrder, order)

            XCTAssertTrue(try app.edit(app.web) { $0.fields[1].value = fixtureValue(3) })
            XCTAssertNotEqual(try app.item(app.web).fields[1].valueID, try app.item(app.api).fields[0].valueID, "같은 내용이라고 묶였다 (#1552)")
            XCTAssertEqual(app.asked, [], "대화상자로 물었다")
        }
    }

    // 상황: 「생성」으로 새 값을 넣고 저장하지 않은 채 닫는다. 아무것도 생성하지 않았으면 그냥 닫는다.
    // 기대: 생성했으면 묻는다. 대상에서 이미 그 값으로 바꿨다면 닫는 순간 잃는다.
    func test_시나리오_4_6_생성한_값이_있으면_닫기_전에_묻는다() throws {
        try everyVault { app in
            let contents = try app.vault.load()
            var form = RegisterForm.replacing(try XCTUnwrap(contents.item(id: app.web)), in: contents)
            XCTAssertFalse(form.hasUnsavedGeneratedValue)
            form.fillGenerated(fixtureValue(9), at: 1)
            XCTAssertTrue(form.hasUnsavedGeneratedValue)
            XCTAssertTrue(try app.text(app.web, "암호") == fixtureValue(1), "저장하지 않았는데 값이 바뀌었다")
        }
    }

    // 상황: 같은 항목의 참조 추가가 열린 채 「수정」을 누른다.
    // 기대: 함께 열지 않는다. 판정은 어느 쪽이 먼저 열렸든 같다(3-1 과 같은 이유).
    func test_시나리오_4_7_같은_항목의_참조_추가와_함께_열지_않는다() {
        let board = ReferenceBoard(itemID: UUID())
        XCTAssertTrue(SameItemWindows.conflicts(open: board.itemID, requested: board.itemID))
        XCTAssertFalse(SameItemWindows.conflicts(open: board.itemID, requested: UUID()))
    }

    // 상황: 맥에 지문을 추가한 뒤 「수정」을 누른다.
    // 기대: 편집 화면을 채우지 않고 복구 코드로 보낸다.
    func test_시나리오_4_8_지문이_바뀌면_편집_화면을_열지_않고_복구로_보낸다() throws {
        try everyVault { app in
            var opened = false
            try self.checkRecovery(app) { _ = try app.edit(app.web) { _ in opened = true } }
            XCTAssertFalse(opened)
        }
    }

    // MARK: 5. 삭제 · 복구

    // 상황: 앱키 하나만 든 항목을 지우려다 확인에서 취소한다.
    // 기대: 사라질 값을 「항목 › 필드」로 묻고, 취소하면 파일이 그대로다.
    func test_시나리오_5_1_그_항목만_쓰는_값이_있으면_묻고_취소하면_그대로다() throws {
        try everyVault { app in
            let before = try app.fileBytes()
            app.answer = false
            XCTAssertFalse(try app.delete(app.appKey))
            XCTAssertEqual(app.asked, ["이 항목만 쓰는 값 1개도 함께 지워집니다: dev/앱키 › appkey"])
            XCTAssertEqual(try app.fileBytes(), before)
        }
    }

    // 상황: 항목 둘을 지우고, 하나는 「복구」로 하나는 ⌘Z 로 되살린다.
    // 기대: 값까지 그대로 돌아오고, 10분이 지나도 지워지지 않는다.
    func test_시나리오_5_2_10분_안에_복구하면_값까지_그대로다() throws {
        try everyVault { app in
            let steps = try app.vault.load().typingSteps(for: try app.item(app.web))
            XCTAssertTrue(try app.delete(app.web))
            XCTAssertTrue(try app.delete(app.appKey))
            XCTAssertEqual(try app.vault.load().visibleItems.map(\.name), ["API"])

            app.clock.advance(VaultContents.deletionGrace - 1)
            try app.restore(app.web)
            XCTAssertEqual(try app.undoDeletion(), "앱키")
            app.clock.advance(VaultContents.deletionGrace)
            try app.purge()
            XCTAssertTrue(try app.vault.load().typingSteps(for: try app.item(app.web)) == steps, "복구한 항목의 값이 다르다")
            XCTAssertTrue(try app.text(app.appKey, "appkey") == fixtureValue(2), "복구한 앱키가 다르다")
        }
    }

    // 상황: 단독으로 쓸 일이 없는 앱키 항목을 정리한다: API 항목에 연결 → 앱키 항목 삭제 → 10분 경과 → API 항목을 고치고 앱키를 바꾼다.
    // 기대: 묻지 않고 지워지고 값은 API 항목에 남아 계속 쓰고 고칠 수 있다. 이제 API 항목만 쓰는 값이라, 그 항목을 지울 때는 묻는다.
    func test_시나리오_5_3_연결한_값은_원래_항목을_지워도_남아_쓰고_고칠_수_있다() throws {
        try everyVault { app in
            try app.addReferences(to: app.api, from: [(app.appKey, ["appkey"])])
            XCTAssertTrue(try app.delete(app.appKey))
            XCTAssertEqual(app.asked, [], "다른 항목도 쓰는 값인데 물었다")
            app.clock.advance(VaultContents.deletionGrace)
            try app.purge()

            XCTAssertNil(try app.vault.load().item(id: app.appKey))
            XCTAssertTrue(try app.text(app.api, "appkey") == fixtureValue(2), "연결한 값이 함께 지워졌다")
            XCTAssertNil(try app.open(app.api).fields[1].reference, "없어진 항목을 함께 바뀌는 곳으로 보인다")
            XCTAssertTrue(try app.edit(app.api) { $0.memo = "메모" })
            XCTAssertTrue(try app.edit(app.api) { $0.fields[1].value = fixtureValue(9) })
            XCTAssertTrue(try app.text(app.api, "appkey") == fixtureValue(9), "바꾼 앱키가 저장되지 않았다")

            XCTAssertTrue(try app.delete(app.api))
            XCTAssertEqual(app.asked, ["이 항목만 쓰는 값 2개도 함께 지워집니다: dev/API › secret 외 1"])
        }
    }

    // 상황: 앱키를 함께 쓰는 두 항목을 10분 안에 차례로 지운다. 두 번째 삭제에서 취소해 본 뒤 확인한다.
    // 기대: 두 번째 삭제가 앱키도 사라진다고 묻는다. 먼저 지운 항목도 곧 사라지므로, 묻지 않으면 앱키를 모르는 사이 잃는다.
    func test_시나리오_5_4_함께_쓰는_항목을_차례로_지우면_값이_사라지기_전에_묻는다() throws {
        try everyVault { app in
            try app.addReferences(to: app.api, from: [(app.appKey, ["appkey"])])
            XCTAssertTrue(try app.delete(app.appKey))
            app.clock.advance(60)

            app.answer = false
            XCTAssertFalse(try app.delete(app.api))
            XCTAssertEqual(app.asked, ["이 항목만 쓰는 값 2개도 함께 지워집니다: dev/API › secret 외 1"])
            app.clock.advance(VaultContents.deletionGrace)
            try app.purge()
            XCTAssertTrue(try app.text(app.api, "appkey") == fixtureValue(2), "취소했는데 값이 사라졌다")
        }
    }

    // 상황: 앱키 항목을 지운 뒤 10분 안에, 앱키를 연결한 API 항목의 편집 화면에서 앱키 줄을 지우고 저장한다.
    // 기대: 「항목 › 필드」로 묻는다. 남은 곳이 삭제 예정 항목뿐이라 10분 뒤 값이 사라진다.
    func test_시나리오_5_5_삭제_예정_항목과_함께_쓰던_값을_편집에서_지워도_묻는다() throws {
        try everyVault { app in
            try app.addReferences(to: app.api, from: [(app.appKey, ["appkey"])])
            XCTAssertTrue(try app.delete(app.appKey))
            app.answer = false
            XCTAssertFalse(try app.edit(app.api) { $0.removeField(at: 1) })
            XCTAssertEqual(app.asked, ["더 쓰는 곳이 없는 값 1개가 함께 지워집니다: dev/API › appkey"])

            app.answer = true
            XCTAssertTrue(try app.edit(app.api) { $0.removeField(at: 1) })
            try app.restore(app.appKey)
            XCTAssertTrue(try app.text(app.appKey, "appkey") == fixtureValue(2), "복구한 항목의 값이 없다")
        }
    }

    // MARK: 6. 상단 바 아이콘이 가려짐

    // 상황: 아이콘이 가려져 Finder 로 금고 윈도우를 열었다.
    // 기대: 단축키로 연 것과 같이 「입력」 · 조회 · 복사가 모두 된다.
    func test_시나리오_6_2_Finder_로_열어도_입력과_조회가_된다() throws {
        try everyVault { app in
            XCTAssertEqual(InputButton.of(try app.item(app.web)), .enabled)
            XCTAssertEqual(try app.open(app.web).fields.map(\.canCopy), [true, true])
        }
    }

    // MARK: 7. 등록

    // 상황: 이름 없이 등록하려 한다.
    // 기대: 저장하지 않고 목록은 그대로다.
    func test_시나리오_7_1_올바르지_않은_내용은_등록하지_않는다() throws {
        try everyVault { app in
            XCTAssertThrowsError(try app.register { $0.fields[0].value = fixtureValue(5) })
            XCTAssertEqual(try app.vault.load().items.count, 3)
        }
    }

    // 상황: 새 로그인을 등록하고 그 자리에서 조회 · 입력 · 수정 · 삭제 · 복구 · 삭제를 이어서 한다.
    // 기대: 등록한 항목이 다른 항목과 똑같이 동작하고, 다른 항목은 그대로다.
    func test_시나리오_7_2_등록한_항목을_조회_입력_수정_삭제한다() throws {
        try everyVault { app in
            let others = try [app.web, app.appKey, app.api].map(app.item)
            let id = try app.register { form in
                form.name = "새 로그인"
                form.renameField(at: 0, to: "계정")
                form.fields[0].value = "dummy-new"
                form.addKey()
                form.renameField(at: 1, to: "암호")
                form.fields[1].value = fixtureValue(5)
            }
            XCTAssertEqual(try app.open(id).fields.map(\.name), ["계정", "암호"])
            let screen = LoginScreen(tabMoves: true)
            XCTAssertEqual(screen.receive(try app.vault.load().typingSteps(for: try app.item(id))), .typed)
            XCTAssertTrue(screen.fields == ["dummy-new", fixtureValue(5)], "등록한 값이 입력되지 않았다")

            XCTAssertTrue(try app.edit(id) { $0.fields[1].value = fixtureValue(6) })
            XCTAssertTrue(try app.text(id, "암호") == fixtureValue(6), "고친 값이 저장되지 않았다")
            XCTAssertTrue(try app.delete(id))
            try app.restore(id)
            XCTAssertTrue(try app.delete(id))
            app.clock.advance(VaultContents.deletionGrace)
            try app.purge()
            XCTAssertNil(try app.vault.load().item(id: id))
            XCTAssertEqual(try [app.web, app.appKey, app.api].map(app.item), others)
        }
    }

    // 상황: 금고가 잠긴 채 「항목 등록」에서 입력하고 저장하다 Touch ID 를 취소한 뒤, 다시 저장한다.
    // 기대: 취소하면 파일이 그대로이고, 같은 입력으로 다시 저장된다. 입력을 잃으면 처음부터 다시 넣어야 한다.
    func test_시나리오_7_4_저장할_때_취소하면_등록하지_않고_다시_저장할_수_있다() throws {
        try everyVault { app in
            var form = RegisterForm.new
            form.name = "새 항목"
            form.fields[0].value = fixtureValue(5)
            let before = try app.fileBytes()
            app.enclave.failure = .cancelled
            XCTAssertThrowsError(try app.save(form))
            XCTAssertEqual(try app.fileBytes(), before)

            app.enclave.failure = nil
            try app.save(form)
            XCTAssertEqual(try app.vault.load().items.map(\.name).filter { $0 == "새 항목" }.count, 1)
        }
    }
}

/// 화면이 하는 순서대로 금고 파일을 읽고 쓰는 앱. 확인 대화상자는 answer 로 답하고 문구를 asked 에 남긴다.
/// 항목 셋이 들어 있다: 웹 로그인(아이디 · 암호), 앱키 하나만 든 항목, 시크릿이 든 API 항목.
private final class ScenarioApp {
    enum Format: CaseIterable {
        case current, withoutTags, withoutValueNames, valuesInFields
    }

    let clock = TestClock()
    let enclave = FakeEnclave()
    let lock: VaultLock
    let vault: VaultFile
    let web = UUID(), appKey = UUID(), api = UUID()
    var answer = true
    private(set) var asked: [String] = []
    private var deletions = DeletionScope()

    init(_ format: Format, at url: URL) throws {
        let clock = self.clock
        lock = VaultLock(store: enclave, now: { clock.now })
        vault = VaultFile(url: url, keySource: lock)
        let new = try lock.prepareNewVault()
        let header = new.header.encoded()
        let body = try JSONSerialization.data(withJSONObject: try self.body(format))
        try (header + (try AES.GCM.seal(body, using: new.masterKey, authenticating: header).combined!)).write(to: url)
    }

    private func body(_ format: Format) throws -> [String: Any] {
        func text(_ name: String, _ value: String, secret: Bool = true) -> [String: Any] {
            ["name": name, "value": value, "isSecret": secret]
        }
        func item(_ id: UUID, _ name: String, _ destination: [String: Any], _ fields: [[String: Any]], _ order: [[String: Any]]) -> [String: Any] {
            ["id": id.uuidString, "environment": "dev", "name": name, "destination": destination, "fields": fields, "inputOrder": order]
        }
        func step(_ name: String) -> [String: Any] { ["field": ["name": name]] }
        let none: [String: Any] = ["none": [String: Any]()]
        let legacy: [String: Any] = ["formatVersion": 1, "pending": [Any](), "items": [
            item(web, "콘솔", ["web": ["host": "login.dev.example.com"]],
                 [text("아이디", "dummy-user", secret: false), text("암호", fixtureValue(1))],
                 [step("아이디"), ["tab": [String: Any]()], step("암호")]),
            item(appKey, "앱키", none, [text("appkey", fixtureValue(2))], [step("appkey")]),
            item(api, "API", none, [text("secret", fixtureValue(3))], [step("secret")]),
        ]]
        guard format != .valuesInFields else { return legacy }
        let contents = try JSONDecoder().decode(VaultContents.self, from: JSONSerialization.data(withJSONObject: legacy))
        guard format == .current else { return try olderBody(contents, version: format == .withoutTags ? 3 : 2) }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(contents)) as? [String: Any])
    }

    // MARK: 읽기

    func fileBytes() throws -> Data { try Data(contentsOf: vault.url) }

    func item(_ id: UUID) throws -> VaultItem { try XCTUnwrap(try vault.load().item(id: id)) }

    func text(_ id: UUID, _ fieldName: String) throws -> String? {
        let contents = try vault.load()
        return contents.text(contents.item(id: id), fieldName)
    }

    /// 조회 화면.
    func open(_ id: UUID) throws -> ItemOverview {
        let contents = try vault.load()
        return ItemOverview.make(try XCTUnwrap(contents.item(id: id)), in: contents, at: clock.now)
    }

    // MARK: 쓰기

    /// 「수정」 → 고치기 → 「저장」. 확인을 거절하면 false 다.
    @discardableResult
    func edit(_ id: UUID, _ change: (inout RegisterForm) throws -> Void) throws -> Bool {
        let contents = try vault.load()
        var form = RegisterForm.replacing(try XCTUnwrap(contents.item(id: id)), in: contents)
        try change(&form)
        return try save(form)
    }

    /// 편집 · 등록 화면의 「저장」.
    @discardableResult
    func save(_ form: RegisterForm) throws -> Bool {
        let draft = try form.build()
        asked = []
        do {
            try vault.update { contents in
                guard try contents.saveConfirmingLastReference(draft, confirm: { self.ask(ValueRemovalNotice.lastReference($0)) }) else {
                    throw Declined()
                }
            }
            return true
        } catch is Declined {
            return false
        }
    }

    /// 「항목 등록」 → 입력 → 「저장」.
    func register(_ fill: (inout RegisterForm) -> Void) throws -> UUID {
        var form = RegisterForm.new
        fill(&form)
        let known = Set(try vault.load().items.map(\.id))
        guard try save(form) else { throw Declined() }
        return try XCTUnwrap(try vault.load().items.first { !known.contains($0.id) }).id
    }

    /// 「참조 추가」 → 항목마다 필드 체크 → 「저장」.
    func addReferences(to target: UUID, from sources: [(item: UUID, fields: [String])]) throws {
        let contents = try vault.load()
        var board = ReferenceBoard(itemID: target)
        for source in sources {
            board.selectItem(source.item)
            for name in source.fields {
                let choice = try XCTUnwrap(contents.referenceFields(of: source.item, for: target).first { $0.name == name })
                XCTAssertNil(board.toggleField(choice, in: contents.item(id: target)))
            }
        }
        try vault.update { try $0.addReferences(board.additions()) }
    }

    /// 목록의 「삭제」. 확인을 거절하면 false 다.
    func delete(_ id: UUID) throws -> Bool {
        asked = []
        do {
            try vault.update { contents in
                guard contents.delete(id: id, at: self.clock.now, confirmValueRemoval: { self.ask(ValueRemovalNotice.itemDeletion($0)) }) else {
                    throw Declined()
                }
            }
        } catch is Declined {
            return false
        }
        deletions.noteDeleted(id)
        return true
    }

    /// 삭제 자리의 「복구」.
    func restore(_ id: UUID) throws {
        try vault.update { try $0.restore(id: id, at: self.clock.now) }
    }

    /// 목록의 ⌘Z. 되살린 항목의 이름이다.
    func undoDeletion() throws -> String? {
        try vault.update { self.deletions.undo(in: &$0, at: self.clock.now)?.name }
    }

    /// 주기 점검이 10분 지난 항목을 지운다.
    func purge() throws {
        try vault.update { _ = $0.purge(at: self.clock.now) }
    }

    private struct Declined: Error {}

    private func ask(_ notice: String) -> Bool {
        asked.append(notice)
        return answer
    }
}

/// 입력란 둘이 있는 로그인 화면. 커서가 있는 입력란에 값이 들어가고, 같은 입력란에 다시 치면 이전 값을 덮는다.
private final class LoginScreen {
    private(set) var fields = ["", ""]
    private var cursor = 0
    private let tabMoves: Bool

    init(tabMoves: Bool) { self.tabMoves = tabMoves }

    func receive(_ steps: [TypingStep]) -> TypingSequence.Outcome {
        TypingSequence.run(steps, send: { step in
            switch step {
            case .text(let value), .paste(let value): fields[cursor] = value
            case .tab: if tabMoves { cursor = min(cursor + 1, fields.count - 1) }
            case .enter: break
            }
            return true
        }, focus: { .field(cursor) }, wait: { _ in })
    }
}

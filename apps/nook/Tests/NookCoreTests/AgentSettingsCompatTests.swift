import CryptoKit
import XCTest
@testable import NookCore

/// 형식 1 금고 본문(필드가 값을 직접 가진다)을 읽어 형식 2(값 참조)로 옮긴다 (#1485). 이전 금고가 열리지 않으면 모든 항목을 잃는다.
final class AgentSettingsCompatTests: XCTestCase {
    private static let id = "6F9619FF-8B86-D011-B42D-00C04FC964FF"
    private static let webID = "7F9619FF-8B86-D011-B42D-00C04FC964FF"
    /// #1467 까지의 본문 모양 그대로다(allowedCommands · environmentName 키가 없다).
    private static let previousBody = """
    {"formatVersion":1,"pending":[],"items":[{"id":"\(id)","environment":"dev","name":"콘솔",\
    "destination":{"none":{}},"fields":[{"name":"암호","value":"\(fixtureValue(1))","isSecret":true}],\
    "inputOrder":[{"field":{"name":"암호"}}]}]}
    """

    /// #1483 까지의 본문: 웹 항목(아이디 · 암호, 두 칸 값이 같다) · 파일 키와 SSH 위임 · 허용 명령 · 환경 변수 이름 · 회전 보류.
    private static var lastBody: String {
        let pem = Data("-----BEGIN DUMMY KEY-----\n".utf8).base64EncodedString()
        return """
        {"formatVersion":1,"pending":[{"itemID":"\(webID)","fieldName":"암호","value":"\(fixtureValue(3))"}],"items":[\
        {"id":"\(webID)","environment":"dev","name":"콘솔","destination":{"web":{"host":"login.dev.example.com"}},\
        "fields":[{"name":"아이디","value":"\(fixtureValue(2))","isSecret":false,"kind":"text"},\
        {"name":"암호","value":"\(fixtureValue(2))","isSecret":true,"kind":"text"}],\
        "inputOrder":[{"field":{"name":"아이디"}},{"tab":{}},{"field":{"name":"암호"}},{"enter":{}}],"allowedCommands":[]},\
        {"id":"\(id)","environment":"prod","name":"bastion","destination":{"none":{}},\
        "fields":[{"name":"PEM","value":"\(pem)","isSecret":true,"kind":"file","fileName":"bastion.pem"},\
        {"name":"token","value":"\(fixtureValue(4))","isSecret":true,"kind":"text","environmentName":"API_TOKEN"}],\
        "inputOrder":[],"allowedCommands":[{"executable":"/usr/bin/ssh","argumentPrefix":["-T"]}],"memo":"메모",\
        "sshDelegation":{"read":false}}]}
        """
    }

    private func sealed(_ body: String, key: SymmetricKey) throws -> Data {
        let header = VaultHeader()
        return header.encoded() + (try AES.GCM.seal(Data(body.utf8), using: key, authenticating: header.encoded()).combined!)
    }

    // 이전 본문의 항목이 그대로 읽힌다.
    func test_이전_금고_본문이_읽힌다() throws {
        let contents = try JSONDecoder().decode(VaultContents.self, from: Data(Self.previousBody.utf8))
        let item = try XCTUnwrap(contents.item(id: UUID(uuidString: Self.id)!))
        XCTAssertEqual(contents.text(item, "암호"), fixtureValue(1))
    }

    // 상황: 형식 1 금고 파일을 가진 사람이 새 앱으로 업데이트하고 단축키로 로그인한다.
    // 기대: 금고 파일이 열리고, 옮긴 항목이 같은 값을 같은 순서로 타이핑한다. 열리지 않거나 값이 바뀌면 모든 로그인을 잃는다.
    func test_옛_형식_금고_파일을_읽어_값이_그대로_타이핑된다() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-legacy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("vault.nook")
        let keys = FixedKeySource()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try sealed(Self.lastBody, key: keys.key).write(to: url)

        let vault = VaultFile(url: url, keySource: keys)
        let contents = try vault.load()
        XCTAssertEqual(contents.formatVersion, VaultContents.currentFormatVersion)
        let web = try XCTUnwrap(contents.item(id: UUID(uuidString: Self.webID)!))
        XCTAssertEqual(try contents.typingSteps(for: web), [.text(fixtureValue(2)), .tab, .text(fixtureValue(2)), .enter])

        // 새 형식으로 다시 쓴 뒤에도 같다.
        try vault.save(contents)
        let reopened = try vault.load()
        XCTAssertEqual(reopened, contents)
        XCTAssertEqual(try reopened.typingSteps(for: web), [.text(fixtureValue(2)), .tab, .text(fixtureValue(2)), .enter])
    }

    // 상황: 형식 1 금고를 옮긴다.
    // 기대: 칸마다 단독 값이 생기고 같은 내용이어도 합치지 않는다(합치면 사람이 모르는 사이 두 칸이 함께 회전된다).
    // 용도는 파일 → 파일 키, 비밀 → 암호, 웹 기본 아이디 칸 → 계정이다. SSH 위임 · 메모는 그대로,
    // 회전 보류는 그 칸이 가리키게 된 값의 보류가 된다. 허용 명령 · 환경 변수 이름은 쓰던 실행이 없어져 버린다(ADR-0059).
    func test_옛_형식을_옮기면_칸마다_단독_값이_생기고_설정은_그대로다() throws {
        let contents = try JSONDecoder().decode(VaultContents.self, from: Data(Self.lastBody.utf8))
        let web = try XCTUnwrap(contents.item(id: UUID(uuidString: Self.webID)!))
        let server = try XCTUnwrap(contents.item(id: UUID(uuidString: Self.id)!))

        XCTAssertEqual(contents.values.count, 4)
        XCTAssertNotEqual(web.fields[0].valueID, web.fields[1].valueID, "같은 내용 값을 저절로 합치지 않는다")
        XCTAssertEqual(web.fields.map(\.purpose), [.account, .password])
        XCTAssertEqual(server.fields.map(\.purpose), [.fileKey, .password])
        XCTAssertEqual(server.credentialKind, .ssh)
        XCTAssertEqual(try contents.resolvedFields(of: server)[0].fileName, "bastion.pem")
        XCTAssertEqual(server.memo, "메모")
        XCTAssertEqual(server.delegation(for: .ssh), Delegation(read: false))
        XCTAssertEqual(web.delegation(for: .ssh), .default)
        XCTAssertEqual(Rotation.pending(contents, itemID: web.id), PendingSecret(valueID: web.fields[1].valueID, value: fixtureValue(3)))
    }

    // 이전 앱이 봉인한 금고 파일도 그대로 열린다.
    func test_이전_앱이_봉인한_금고_파일이_열린다() throws {
        let key = SymmetricKey(size: .bits256)
        let contents = try VaultFile.open(try sealed(Self.previousBody, key: key), key: key)
        XCTAssertEqual(contents.items.map(\.name), ["콘솔"])
    }

    // 모르는 형식(앞으로의 앱이 쓴 본문)은 읽지 않는다. 모르는 칸을 버린 채 다시 쓰면 그 칸을 잃는다.
    func test_모르는_형식의_금고_본문은_읽지_않는다() throws {
        let key = SymmetricKey(size: .bits256)
        let body = #"{"formatVersion":99,"items":[],"values":[],"pending":[]}"#
        XCTAssertThrowsError(try VaultFile.open(try sealed(body, key: key), key: key)) {
            XCTAssertEqual($0 as? VaultFile.Failure, .unsupportedVersion)
        }
    }

    // 상황: 마지막 수단 실행이 있던 버전이 지금 형식으로 허용 명령 · 환경 변수 이름을 적은 금고를 새 앱으로 연다 (ADR-0059 결정 1).
    // 기대: 형식 버전을 올리지 않은 채 그 키들을 무시하고 읽어, 값 · 용도 · 인증 방식이 그대로다. 다시 쓰면 그 키는 남지 않는다.
    // 모르는 키로 읽기가 실패하면 금고 전체가 열리지 않는다.
    func test_허용_명령과_환경_변수_이름이_든_금고도_형식_버전_그대로_읽는다() throws {
        var draft = ItemDraft(item: VaultItem(environment: "dev", name: "api", destination: .none, fields: [], inputOrder: [],
                                              authScheme: AuthScheme(baseURL: "https://api.example.com",
                                                                     placements: [.init(purpose: .secret, location: .header, name: "X-Token")])))
        draft.addText("토큰", fixtureValue(2), purpose: .secret)
        let saved = try vaultContents(draft)
        var body = try XCTUnwrap(try JSONSerialization.jsonObject(with: try JSONEncoder().encode(saved)) as? [String: Any])
        var items = try XCTUnwrap(body["items"] as? [[String: Any]])
        items[0]["allowedCommands"] = [["executable": "/usr/bin/curl", "argumentPrefix": ["-s"]]]
        var fields = try XCTUnwrap(items[0]["fields"] as? [[String: Any]])
        fields[0]["environmentName"] = "API_TOKEN"
        items[0]["fields"] = fields
        body["items"] = items
        let previous = try JSONSerialization.data(withJSONObject: body)
        XCTAssertEqual(body["formatVersion"] as? Int, VaultContents.currentFormatVersion)

        let key = SymmetricKey(size: .bits256)
        let opened = try VaultFile.open(try sealed(String(decoding: previous, as: UTF8.self), key: key), key: key)
        XCTAssertEqual(opened, saved)
        XCTAssertEqual(opened.formatVersion, VaultContents.currentFormatVersion)
        let rewritten = String(decoding: try JSONEncoder().encode(opened), as: UTF8.self)
        XCTAssertFalse(rewritten.contains("allowedCommands"), rewritten)
        XCTAssertFalse(rewritten.contains("environmentName"), rewritten)
    }
}

import CryptoKit
import XCTest
@testable import NookCore

/// #1468 이전 금고 본문(허용 목록 · 환경 변수 이름 없음)을 읽는다. 이전 금고가 열리지 않으면 모든 항목을 잃는다.
final class AgentSettingsCompatTests: XCTestCase {
    private static let id = "6F9619FF-8B86-D011-B42D-00C04FC964FF"
    /// #1467 까지의 본문 모양 그대로다(allowedCommands · environmentName 키가 없다).
    private static let previousBody = """
    {"formatVersion":1,"pending":[],"items":[{"id":"\(id)","environment":"dev","name":"콘솔",\
    "destination":{"none":{}},"fields":[{"name":"암호","value":"\(fixtureValue(1))","isSecret":true}],\
    "inputOrder":[{"field":{"name":"암호"}}]}]}
    """

    // 이전 본문의 항목은 허용 목록이 비어 있게(전부 거부) 읽히고, 칸은 정한 환경 변수 이름이 없게 읽힌다.
    func test_이전_금고_본문은_허용_목록_없음으로_읽힌다() throws {
        let contents = try JSONDecoder().decode(VaultContents.self, from: Data(Self.previousBody.utf8))
        let item = try XCTUnwrap(contents.item(id: UUID(uuidString: Self.id)!))
        XCTAssertEqual(item.allowedCommands, [])
        XCTAssertNil(item.fields[0].environmentName)
        XCTAssertEqual(item.fields[0].value, fixtureValue(1))
        XCTAssertFalse(item.permits(resolvedExecutable: "/bin/echo", arguments: []))
    }

    // 이전 앱이 봉인한 금고 파일도 그대로 열린다.
    func test_이전_앱이_봉인한_금고_파일이_열린다() throws {
        let key = SymmetricKey(size: .bits256)
        let header = VaultHeader()
        let sealed = try AES.GCM.seal(Data(Self.previousBody.utf8), using: key, authenticating: header.encoded()).combined!
        let contents = try VaultFile.open(header.encoded() + sealed, key: key)
        XCTAssertEqual(contents.items.map(\.name), ["콘솔"])
    }

    // 허용 목록과 환경 변수 이름은 금고 본문에 저장되고 다시 열면 그대로다.
    func test_허용_목록과_환경_변수_이름은_금고_본문에_남는다() throws {
        let item = VaultItem(environment: "dev", name: "api", destination: .none,
                             fields: [.init(name: "암호", value: fixtureValue(2), isSecret: true, environmentName: "PASSWORD")],
                             inputOrder: [], allowedCommands: [AllowedCommand(executable: "/usr/bin/curl", argumentPrefix: ["-s"])])
        let decoded = try JSONDecoder().decode(VaultContents.self, from: try JSONEncoder().encode(VaultContents(items: [item])))
        XCTAssertEqual(decoded.items, [item])
    }
}

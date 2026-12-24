import CryptoKit
import XCTest
@testable import NookCore

/// 스키마 버전 4 → 5 마이그레이션 (docs/design/migrations/vault-v5.md, #1576).
final class VaultV4MigrationTests: XCTestCase {
    /// 0.39.0 의 코드가 저장한 스키마 버전 4 본문(더미 값). 고치지 않는다: 지금 코드로 다시 만들면 실제 이전 금고와 달라져도 드러나지 않는다.
    /// 태그 순서는 서비스 · 상용 · 개발 · 안 쓰는 태그 · 담당이다. 항목에 붙인 차례는 태그 순서와 다르다.
    private static let v4 = #"""
        {"formatVersion":4,"items":[{"delegations":{},"destination":{"none":{}},"environment":"","fields":[{"name":"암호","passwordRule":{"length":16,"minimumDigits":1,"minimumLowercase":1,"minimumSymbols":2,"minimumUppercase":1,"name":"기본","symbols":"!@#%^*-_="},"purpose":"password","valueID":"00000000-0000-0000-0000-000000000010"}],"id":"00000000-0000-0000-0000-000000000001","inPasswordsApp":false,"inputOrder":[{"field":{"name":"암호"}}],"name":"콘솔","tagIDs":["00000000-0000-0000-0000-000000000102","00000000-0000-0000-0000-000000000101"]},{"delegations":{},"destination":{"none":{}},"environment":"","fields":[{"name":"암호","purpose":"password","valueID":"00000000-0000-0000-0000-000000000020"}],"id":"00000000-0000-0000-0000-000000000002","inPasswordsApp":false,"inputOrder":[{"field":{"name":"암호"}}],"name":"젠킨스","tagIDs":["00000000-0000-0000-0000-000000000101"]},{"delegations":{},"destination":{"none":{}},"environment":"","fields":[{"name":"암호","purpose":"password","valueID":"00000000-0000-0000-0000-000000000030"}],"id":"00000000-0000-0000-0000-000000000003","inPasswordsApp":false,"inputOrder":[{"field":{"name":"암호"}}],"memo":"메모","name":"API","tagIDs":["00000000-0000-0000-0000-000000000105","00000000-0000-0000-0000-000000000103","00000000-0000-0000-0000-000000000101"]},{"delegations":{},"deletionRequestedAt":800000000,"destination":{"none":{}},"environment":"","fields":[{"name":"암호","purpose":"password","valueID":"00000000-0000-0000-0000-000000000040"}],"id":"00000000-0000-0000-0000-000000000004","inPasswordsApp":false,"inputOrder":[{"field":{"name":"암호"}}],"name":"지난 삭제","tagIDs":["00000000-0000-0000-0000-000000000103"]},{"delegations":{},"deletionRequestedAt":800000300,"destination":{"none":{}},"environment":"","fields":[{"name":"암호","purpose":"password","valueID":"00000000-0000-0000-0000-000000000050"}],"id":"00000000-0000-0000-0000-000000000005","inPasswordsApp":false,"inputOrder":[{"field":{"name":"암호"}}],"name":"방금 삭제","tagIDs":["00000000-0000-0000-0000-000000000101","00000000-0000-0000-0000-000000000102"]},{"delegations":{},"destination":{"none":{}},"environment":"","fields":[{"name":"암호","purpose":"password","valueID":"00000000-0000-0000-0000-000000000060"}],"id":"00000000-0000-0000-0000-000000000006","inPasswordsApp":false,"inputOrder":[{"field":{"name":"암호"}}],"name":"로키","tagIDs":["00000000-0000-0000-0000-000000000102"]},{"delegations":{},"destination":{"none":{}},"environment":"","fields":[{"name":"암호","purpose":"password","valueID":"00000000-0000-0000-0000-000000000070"}],"id":"00000000-0000-0000-0000-000000000007","inPasswordsApp":false,"inputOrder":[{"field":{"name":"암호"}}],"name":"태그 없음","tagIDs":[]}],"registeredPrograms":[],"tags":[{"id":"00000000-0000-0000-0000-000000000101","name":"서비스"},{"id":"00000000-0000-0000-0000-000000000102","name":"상용"},{"id":"00000000-0000-0000-0000-000000000103","name":"개발"},{"id":"00000000-0000-0000-0000-000000000104","name":"안 쓰는 태그"},{"id":"00000000-0000-0000-0000-000000000105","name":"담당"}],"values":[{"content":"v4-password-1","id":"00000000-0000-0000-0000-000000000010","isSecret":true,"kind":"text","name":"암호"},{"content":"v4-password-2","id":"00000000-0000-0000-0000-000000000020","isSecret":true,"kind":"text","name":"암호"},{"content":"v4-password-3","id":"00000000-0000-0000-0000-000000000030","isSecret":true,"kind":"text","name":"암호"},{"content":"v4-password-4","id":"00000000-0000-0000-0000-000000000040","isSecret":true,"kind":"text","name":"암호"},{"content":"v4-password-5","id":"00000000-0000-0000-0000-000000000050","isSecret":true,"kind":"text","name":"암호"},{"content":"v4-password-6","id":"00000000-0000-0000-0000-000000000060","isSecret":true,"kind":"text","name":"암호"},{"content":"v4-password-7","id":"00000000-0000-0000-0000-000000000070","isSecret":true,"kind":"text","name":"암호"}]}
        """#

    private let keys = FixedKeySource()
    private var directory: URL!
    private var url: URL { directory.appendingPathComponent("vault.nook") }
    /// 「지난 삭제」는 삭제 예정이 된 지 꼭 10분, 「방금 삭제」는 5분이다.
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_600)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-v4-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func migrated(at now: Date) throws -> VaultContents {
        let decoder = JSONDecoder()
        decoder.userInfo[VaultContents.nowKey] = now
        return try decoder.decode(VaultContents.self, from: Data(Self.v4.utf8))
    }

    private func item(_ name: String, in contents: VaultContents) throws -> VaultItem {
        try XCTUnwrap(contents.items.first { $0.name == name })
    }

    // 상황: 태그를 쓰던 사람이 업데이트한 뒤 금고를 연다.
    // 기대: 순서가 앞선 태그가 상위, 다음 태그가 하위다. 붙인 차례는 영향을 주지 않는다. 자리가 없는 세 번째 태그는 이름이 메모에 남는다.
    // 하위로만 쓰인 태그는 상위에 빈 채로 생기지 않고, 어디에도 붙이지 않은 태그는 상위로 남는다.
    func test_태그는_순서대로_상위와_하위가_된다() throws {
        let contents = try migrated(at: now)
        XCTAssertEqual(contents.formatVersion, 5)
        func path(_ name: String) throws -> String? { contents.categories.path(of: try item(name, in: contents).categoryID) }
        XCTAssertEqual(try path("콘솔"), "서비스 › 상용")
        XCTAssertEqual(try path("젠킨스"), "서비스")
        XCTAssertEqual(try path("API"), "서비스 › 개발")
        XCTAssertEqual(try path("로키"), "상용")
        XCTAssertNil(try path("태그 없음"))
        XCTAssertEqual(try item("API", in: contents).memo, "메모\n이전 태그: 담당")
        XCTAssertNil(try item("콘솔", in: contents).memo)
        XCTAssertEqual(CategorySection.make([], categories: contents.categories, includingEmpty: true).map { "\($0.title): \($0.children.map(\.title))" },
                       [#"서비스: ["상용", "개발"]"#, "상용: []", "안 쓰는 태그: []"])
        XCTAssertEqual(Set(contents.categories.map(\.id)).count, contents.categories.count, "같은 이름의 상위와 하위가 id 를 함께 쓴다")
    }

    // 상황: 삭제 예정 항목이 남은 채 업데이트한다. 새 버전에는 복구 버튼이 없다.
    // 기대: 10분이 지난 항목은 그 값까지 없어지고, 지나지 않은 항목은 일반 항목으로 남는다.
    func test_삭제_예정은_지났으면_지우고_아니면_일반_항목이_된다() throws {
        let contents = try migrated(at: now)
        XCTAssertFalse(contents.items.contains { $0.name == "지난 삭제" })
        XCTAssertFalse(contents.values.contains { $0.content == "v4-password-4" }, "지운 항목의 값이 남았다")
        XCTAssertEqual(contents.text(try item("방금 삭제", in: contents), "암호"), "v4-password-5")
        XCTAssertEqual(contents.items.count, 6)
        XCTAssertEqual(try migrated(at: now.addingTimeInterval(-1)).items.count, 7)
        XCTAssertEqual(try item("콘솔", in: contents).fields[0].passwordRule, .standard)
    }

    // 상황: 태그가 서비스 10개 · 환경 12개인 금고를 옮긴다. 하위는 상위마다 따로 생겨 전체 상한 100개를 넘는다.
    // 기대: 하나도 자르지 않고, 옮긴 뒤 항목을 고쳐 저장해도 그대로다. 새로 만드는 것만 거절한다. 자르면 사람이 모르는 사이 분류를 잃는다.
    func test_옮긴_카테고리가_상한을_넘어도_자르지_않는다() throws {
        let services = (0..<10).map { ["id": UUID().uuidString, "name": "서비스 \($0)"] }
        let environments = (0..<12).map { ["id": UUID().uuidString, "name": "환경 \($0)"] }
        var body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Self.v4.utf8)) as? [String: Any])
        let sample = try XCTUnwrap((body["items"] as? [[String: Any]])?.first { $0["name"] as? String == "젠킨스" })
        body["tags"] = services + environments
        body["items"] = services.flatMap { service in
            environments.map { environment in
                sample.merging(["id": UUID().uuidString, "tagIDs": [service["id"]!, environment["id"]!]]) { $1 }
            }
        }
        var contents = try JSONDecoder().decode(VaultContents.self, from: JSONSerialization.data(withJSONObject: body))
        XCTAssertEqual(contents.categories.count, 10 + 10 * 12)
        XCTAssertGreaterThan(contents.categories.count, VaultCategory.totalLimit)
        let before = contents.categories
        try contents.save(contents.items[0])
        contents = try JSONDecoder().decode(VaultContents.self, from: JSONEncoder().encode(contents))
        XCTAssertEqual(contents.categories, before)
        XCTAssertFalse(contents.items.contains { contents.categories.path(of: $0.categoryID) == nil })
        XCTAssertThrowsError(try contents.createCategory("하나 더")) { XCTAssertEqual($0 as? VaultCategory.Rejection, .tooMany) }
    }

    // 상황: 금고를 여러 번 읽은 뒤 연다. 기대: 저장 전에는 읽을 때마다 결과가 같고, 열 때 한 번만 버전 5 로 저장하며 원본이 사본으로 남는다.
    // 미루면 삭제 예정이던 항목이 처음에는 보이다가 다음에 열 때 말없이 사라진다.
    func test_열_때_바로_옮겨_저장하고_원본을_사본으로_남긴다() throws {
        XCTAssertEqual(try migrated(at: now), try migrated(at: now))
        let header = VaultHeader().encoded()
        let file = header + (try AES.GCM.seal(Data(Self.v4.utf8), using: keys.key, authenticating: header).combined!)
        try file.write(to: url)
        let vault = VaultFile(url: url, keySource: keys)
        let read = try vault.load()
        XCTAssertTrue(try vault.persistMigration())
        XCTAssertEqual(try VaultFile.openVersioned(try Data(contentsOf: url), key: keys.key).version, 5)
        XCTAssertEqual(try vault.load(), read)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("vault.v4.nook")), file)
        let saved = try Data(contentsOf: url)
        XCTAssertFalse(try vault.persistMigration())
        XCTAssertEqual(try Data(contentsOf: url), saved, "옮긴 금고를 열 때마다 다시 쓴다")
        XCTAssertFalse(try VaultFile(url: directory.appendingPathComponent("none.nook"), keySource: keys).persistMigration())
    }
}

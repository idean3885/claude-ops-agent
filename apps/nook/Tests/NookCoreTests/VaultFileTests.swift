import CryptoKit
import XCTest
@testable import NookCore

/// 금고 파일 (ADR-0053 「도메인」 금고 파일): 마스터 키로 AES-GCM 암호화한 파일 하나.
final class VaultFileTests: XCTestCase {
    private var directory: URL!
    private var url: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-vault-\(UUID().uuidString)")
        url = directory.appendingPathComponent("Nook/vault.nook")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func contents() throws -> VaultContents {
        let draft = try webItem(password: fixtureValue(80))
        var contents = try vaultContents(draft)
        contents.pending = [PendingSecret(valueID: draft.item.fields[1].valueID, value: fixtureValue(81))]
        return contents
    }

    // 같은 키로 연 금고는 저장한 항목 · 보류를 그대로 돌려줘야 단축키 · 회전이 이어진다. 파일에는 평문 값이 없어야 한다.
    func test_봉인한_금고는_같은_키로_열면_그대로이고_파일에_평문이_없다() throws {
        let original = try contents()
        let vault = try setUpVault(at: url)
        try vault.save(original)
        XCTAssertEqual(try vault.load(), original)

        let raw = try Data(contentsOf: url)
        XCTAssertTrue(raw.starts(with: VaultHeader.magic))
        for secret in [fixtureValue(80), fixtureValue(81), "dummy-user", "login.dev.example.com"] {
            XCTAssertNil(raw.range(of: Data(secret.utf8)), secret)
        }
    }

    // 다른 키(다른 기기 · 잃은 키를 새로 만든 경우)로는 열리지 않아야 한다.
    func test_다른_키로_열면_실패한다() throws {
        let vault = try setUpVault(at: url)
        try vault.save(try contents())
        let other = VaultFile(url: url, keySource: FixedKeySource(key: SymmetricKey(size: .bits256)))
        XCTAssertThrowsError(try other.load()) { XCTAssertEqual($0 as? VaultFile.Failure, .unreadable) }
    }

    // 백업 사본 · 디스크에서 바이트가 바뀌면(본문 · 머리 모두) 열리지 않아야 한다. 바뀐 값을 입력하지 않는다.
    func test_본문이나_머리를_바꾸면_열리지_않는다() throws {
        let key = SymmetricKey(size: .bits256)
        let sealed = try VaultFile.seal(try contents(), header: VaultHeader(), key: key)
        XCTAssertNoThrow(try VaultFile.open(sealed, key: key))

        var body = sealed
        body[body.count - 20] ^= 0x01
        XCTAssertThrowsError(try VaultFile.open(body, key: key)) { XCTAssertEqual($0 as? VaultFile.Failure, .unreadable) }

        let slotted = try VaultFile.seal(try contents(), header: VaultHeader(wrappedKeys: [.init(kind: 1, data: Data([1, 2, 3]))]), key: key)
        var header = slotted
        // 첫 자리의 키 바이트(매직 8 · 버전 2 · 자리 수 1 · 종류 1 · 길이 4 다음)
        header[VaultHeader.magic.count + 8] ^= 0x01
        XCTAssertThrowsError(try VaultFile.open(header, key: key)) { XCTAssertEqual($0 as? VaultFile.Failure, .unreadable) }

        var magic = sealed
        magic[0] ^= 0x01
        XCTAssertThrowsError(try VaultFile.open(magic, key: key)) { XCTAssertEqual($0 as? VaultFile.Failure, .notVault) }
        XCTAssertThrowsError(try VaultFile.open(sealed.prefix(5), key: key)) { XCTAssertEqual($0 as? VaultFile.Failure, .notVault) }
    }

    // 감싼 마스터 키 자리(보안 칩 · 복구 코드)는 머리에 그대로 실린다.
    func test_머리의_감싼_키_자리는_그대로_읽힌다() throws {
        let header = VaultHeader(wrappedKeys: [.init(kind: 1, data: Data(repeating: 7, count: 300)), .init(kind: 2, data: Data([9]))])
        let sealed = try VaultFile.seal(.empty, header: header, key: SymmetricKey(size: .bits256))
        XCTAssertEqual(try VaultHeader.split(sealed).header, header)
    }

    // 항목을 저장할 때 머리를 비우면 감싼 키 자리를 잃어 다음 실행에서 금고를 열 수 없다. 저장은 머리를 그대로 둔다.
    func test_항목을_저장해도_감싼_키_자리가_그대로_남는다() throws {
        let keys = FixedKeySource()
        let header = VaultHeader(wrappedKeys: [.init(kind: 1, data: Data([1, 2])), .init(kind: 2, data: Data([3]))])
        let vault = VaultFile(url: url, keySource: keys)
        try vault.create(header: header, key: keys.key)
        try vault.update { try $0.save(try webItem()) }
        XCTAssertEqual(try VaultHeader.split(try Data(contentsOf: url)).header, header)
    }

    // 쓰는 도중 멈춰도 이전 금고가 온전해야 항목을 잃지 않는다. 쓰기는 제자리 덮어쓰기가 아니라 새 파일로 바꿔 끼우기다.
    // 이전 파일을 가리키는 하드 링크가 이전 바이트를 그대로 가지면, 이전 파일을 고쳐 쓰지 않은 것이다.
    func test_쓰기는_새_파일을_바꿔_끼워_이전_파일을_고쳐_쓰지_않는다() throws {
        let vault = try setUpVault(at: url)
        try vault.save(try contents())
        let before = try Data(contentsOf: url)
        let link = directory.appendingPathComponent("previous")
        try FileManager.default.linkItem(at: url, to: link)

        try vault.update { try $0.save(try webItem("other.example.com")) }

        XCTAssertEqual(try Data(contentsOf: link), before)
        XCTAssertNotEqual(try Data(contentsOf: url), before)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        XCTAssertEqual(leftovers, ["vault.nook"])
    }

    // 금고는 이 사용자만 읽는다. 파일 0600, 디렉토리 0700.
    func test_금고_파일은_소유자만_읽고_쓴다() throws {
        _ = try setUpVault(at: url)
        let fileMode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        let directoryMode = try FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.posixPermissions] as? Int
        XCTAssertEqual(fileMode, 0o600)
        XCTAssertEqual(directoryMode, 0o700)
    }

    // 키를 꺼내지 못하면 아무것도 쓰지 않는다. 이전 금고가 그대로 남는다.
    func test_키를_꺼내지_못하면_이전_금고를_건드리지_않는다() throws {
        let keys = FixedKeySource()
        let vault = try setUpVault(at: url, keys: keys)
        try vault.save(try contents())
        let before = try Data(contentsOf: url)
        keys.failure = VaultFile.Failure.unreadable
        XCTAssertThrowsError(try vault.save(.empty))
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    // 금고가 없을 때 저장이 키를 새로 만들면 복구 코드를 보이지 않은 금고가 생긴다. 처음 설정만 금고를 만든다.
    func test_처음_설정_전에는_저장하지_않고_있는_금고를_새로_덮어쓰지_않는다() throws {
        let keys = FixedKeySource()
        let vault = VaultFile(url: url, keySource: keys)
        let original = try contents()
        XCTAssertEqual(try vault.load(), .empty)
        XCTAssertThrowsError(try vault.save(original)) { XCTAssertEqual($0 as? VaultFile.Failure, .notSetUp) }
        XCTAssertFalse(vault.exists)

        try vault.create(header: VaultHeader(), key: keys.key)
        try vault.save(original)
        XCTAssertThrowsError(try vault.create(header: VaultHeader(), key: keys.key)) {
            XCTAssertEqual($0 as? VaultFile.Failure, .alreadyExists)
        }
        XCTAssertEqual(try vault.load(), original)
    }
}

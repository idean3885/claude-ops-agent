import XCTest
import Security
import PasswordsCore
@testable import PasswordsKeychain

/// 팀 ID 가 없는 서명은 빌드 지문이 파티션이라, 다시 빌드하면 항목을 처음 읽을 때 키체인 암호를 묻는다.
/// 업데이트 뒤 키체인 암호 한 번으로 모든 항목의 파티션을 새 빌드 지문으로 옮긴다 (#1427).
final class KeychainPartitionTests: XCTestCase {
    private var directory: URL!
    private var keychain: SecKeychain!
    private var store: KeychainCredentialStore!
    private let keychainUnlockDummy = UUID().uuidString
    private let newBuild = "cdhash:" + String(repeating: "ab", count: 20)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbp-part-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var created: SecKeychain?
        let path = directory.appendingPathComponent("test.keychain").path
        XCTAssertEqual(SecKeychainCreate(path, UInt32(keychainUnlockDummy.utf8.count), keychainUnlockDummy, false, nil, &created), errSecSuccess)
        keychain = try XCTUnwrap(created)
        store = KeychainCredentialStore(keychain: keychain, service: "ops-agent.menubar-passwords.partition-test")
    }

    override func tearDownWithError() throws {
        if let keychain { SecKeychainDelete(keychain) }
        try? FileManager.default.removeItem(at: directory)
    }

    private func host(_ raw: String) throws -> HostName { try HostName(normalizing: raw) }

    func test_파티션이_새_빌드_지문_하나가_아니면_옮길_대상이다() throws {
        let h = try host("a.example.com")
        try store.put(CredentialEntry(host: h, username: "u", password: fixtureValue(1)))
        XCTAssertNotEqual(try store.partitions(host: h), [newBuild])
        XCTAssertEqual(try store.hostsNeedingPartition(newBuild), [h])
    }

    func test_키체인_암호로_파티션을_새_빌드_지문_하나로_옮기고_값은_그대로다() throws {
        let h = try host("a.example.com")
        try store.put(CredentialEntry(host: h, username: "u", password: fixtureValue(2)))
        XCTAssertEqual(SecKeychainUnlock(keychain, UInt32(keychainUnlockDummy.utf8.count), keychainUnlockDummy, true), errSecSuccess)
        try store.setPartition(newBuild, host: h, keychainPassword: keychainUnlockDummy)
        XCTAssertEqual(try store.partitions(host: h), [newBuild])
        XCTAssertEqual(try store.hostsNeedingPartition(newBuild), [])
        XCTAssertEqual(try store.get(host: h)?.password, fixtureValue(2))
    }

    func test_키체인_암호가_틀리면_파티션을_바꾸지_않는다() throws {
        let h = try host("a.example.com")
        try store.put(CredentialEntry(host: h, username: "u", password: fixtureValue(3)))
        let before = try store.partitions(host: h)
        XCTAssertThrowsError(try store.setPartition(newBuild, host: h, keychainPassword: "wrong-" + keychainUnlockDummy))
        XCTAssertEqual(try store.partitions(host: h), before)
    }

    func test_파티션_목록_부호화는_왕복한다() throws {
        let encoded = try KeychainCredentialStore.encodePartitions([newBuild])
        XCTAssertEqual(KeychainCredentialStore.decodePartitions(encoded), [newBuild])
    }
}

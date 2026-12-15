import CryptoKit
import Security
import XCTest
import NookCore
@testable import NookKeychain

/// 이관이 실제 키체인 항목을 읽어 금고에 넣는 왕복 (#1469). 사용자 키체인을 건드리지 않도록 임시 키체인 파일에서 확인한다.
final class KeychainImportReaderTests: XCTestCase {
    private var directory: URL!
    private var keychain: SecKeychain!
    private var vault: VaultFile!
    private let keychainUnlockDummy = UUID().uuidString
    private let service = "example.scripts.test"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var created: SecKeychain?
        let path = directory.appendingPathComponent("test.keychain").path
        XCTAssertEqual(SecKeychainCreate(path, UInt32(keychainUnlockDummy.utf8.count), keychainUnlockDummy, false, nil, &created), errSecSuccess)
        keychain = try XCTUnwrap(created)
        let key = SymmetricKey(size: .bits256)
        vault = VaultFile(url: directory.appendingPathComponent("vault.nook"), keySource: MemoryKey(key))
        try vault.create(header: VaultHeader(), key: key)
    }

    override func tearDownWithError() throws {
        if let keychain { SecKeychainDelete(keychain) }
        try? FileManager.default.removeItem(at: directory)
    }

    /// 스크립트가 만든 일반 암호 항목(계정 속성 = 키 이름)을 재현한다.
    private func addGenericPassword(account: String, value: String) {
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(value.utf8),
            kSecUseKeychain as String: keychain!,
            kSecUseDataProtectionKeychain as String: false,
        ]
        XCTAssertEqual(SecItemAdd(attributes as CFDictionary, nil), errSecSuccess)
    }

    // 원천 1: 키체인 서비스의 「항목/칸」 키가 금고의 한 항목 칸으로 값까지 그대로 들어가야 스크립트 자격을 옮긴 것이다.
    func test_키체인_서비스의_키를_읽어_항목의_칸_값으로_옮긴다() throws {
        addGenericPassword(account: "example/dev/api-key", value: fixtureValue(20))
        addGenericPassword(account: "example/dev/api-secret", value: fixtureValue(21))
        addGenericPassword(account: "deploy-token", value: fixtureValue(22))
        let reader = KeychainImportReader(keychain: keychain)

        let plan = try KeychainImport.plan(.service(service), source: reader)
        XCTAssertEqual(plan.items.map(\.reference), ["deploy-token", "example/dev"])
        let result = try KeychainImport.run(plan, source: reader, vault: vault)

        XCTAssertEqual(result.originalKeys, 3)
        XCTAssertEqual(result.movedKeys, 3)
        XCTAssertTrue(result.allowsDeletingSource)
        let contents = try vault.load()
        let items = contents.items
        let grouped = try XCTUnwrap(items.first { $0.reference == "example/dev" })
        XCTAssertEqual(grouped.fields.map(\.name), ["api-key", "api-secret"])
        XCTAssertEqual(try contents.resolvedFields(of: grouped).map(\.value), [fixtureValue(20), fixtureValue(21)])
        let single = try XCTUnwrap(items.first { $0.name == "deploy-token" })
        XCTAssertEqual(try contents.resolvedFields(of: single).first { $0.name == "값" }?.value, fixtureValue(22))
    }

    // 원천 2: 이전 암호 앱이 남긴 항목(이 앱만 신뢰 · 암호 요구)도 값까지 웹 항목으로 옮기고, 보류는 옮기지 않는다.
    func test_이전_암호_앱_항목을_읽어_웹_항목으로_옮기고_보류는_남긴다() throws {
        let host = try HostName(normalizing: "login.dev.example.com")
        let previous = KeychainCredentialStore(keychain: keychain, service: KeychainImport.previousAppService)
        let pending = KeychainCredentialStore(keychain: keychain, service: KeychainImport.previousAppPendingService)
        try previous.put(CredentialEntry(host: host, username: "dummy-user", password: fixtureValue(23)))
        try pending.put(CredentialEntry(host: host, username: "dummy-user", password: fixtureValue(24)))
        let reader = KeychainImportReader(keychain: keychain)

        let plan = try KeychainImport.plan(.previousApp, source: reader)
        XCTAssertEqual(plan.pendingAccounts, [host.value])
        let result = try KeychainImport.run(plan, source: reader, vault: vault)

        XCTAssertEqual(result.service, KeychainImport.previousAppService)
        XCTAssertTrue(result.allowsDeletingSource)
        let contents = try vault.load()
        let item = try XCTUnwrap(contents.items.first)
        XCTAssertEqual(item.destination, .web(host: host))
        XCTAssertEqual(try contents.typingSteps(for: item), [.text("dummy-user"), .tab, .text(fixtureValue(23))])
        XCTAssertNotNil(try previous.get(host: host), "앱은 원래 항목을 지우지 않는다")
    }

    // 없는 서비스는 빈 목록이다. 오류로 막지 않고 「옮길 키 없음」으로 보인다.
    func test_항목이_없는_서비스는_빈_목록이다() throws {
        XCTAssertEqual(try KeychainImportReader(keychain: keychain).accountNames(service: "missing.example"), [])
    }
}

private final class MemoryKey: MasterKeySource {
    let key: SymmetricKey
    init(_ key: SymmetricKey) { self.key = key }
    func masterKey(for header: VaultHeader) throws -> SymmetricKey { key }
}

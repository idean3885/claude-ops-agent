import XCTest
import Security
import PasswordsCore
@testable import PasswordsKeychain

/// 캐시 항목을 파일 기반 키체인에 두는 자리. 사용자 키체인을 건드리지 않도록 임시 키체인 파일에서 확인한다.
final class KeychainCredentialStoreTests: XCTestCase {
    private var directory: URL!
    private var keychain: SecKeychain!
    private var store: KeychainCredentialStore!
    private let testService = "ops-agent.menubar-passwords.test"
    private let keychainUnlockDummy = UUID().uuidString

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbp-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("test.keychain").path
        var created: SecKeychain?
        let status = SecKeychainCreate(path, UInt32(keychainUnlockDummy.utf8.count), keychainUnlockDummy, false, nil, &created)
        XCTAssertEqual(status, errSecSuccess)
        keychain = try XCTUnwrap(created)
        store = KeychainCredentialStore(keychain: keychain, service: testService)
    }

    override func tearDownWithError() throws {
        if let keychain { SecKeychainDelete(keychain) }
        try? FileManager.default.removeItem(at: directory)
    }

    private func host(_ raw: String) throws -> HostName { try HostName(normalizing: raw) }

    // 등록한 항목을 단축키에서 다시 꺼내야 입력할 수 있고, 지운 항목은 남지 않아야 폐기가 된다.
    func test_등록한_항목을_꺼내고_지우면_남지_않는다() throws {
        let entry = CredentialEntry(host: try host("login.dev.example.com"), username: "dummy-user", password: fixtureValue(2))
        try store.put(entry)
        XCTAssertEqual(try store.get(host: entry.host), entry)
        XCTAssertEqual(try store.list(), [entry.host])

        try store.delete(host: entry.host)
        XCTAssertNil(try store.get(host: entry.host))
        XCTAssertEqual(try store.list(), [])
    }

    // 회전의 보류 칸은 같은 키체인의 다른 서비스 이름이다. 섞이면 확정 전의 새 암호가 단축키로 입력된다 (#1422).
    func test_보류_칸은_본_항목과_섞이지_않고_확정하면_본_항목만_바뀐다() throws {
        let pending = KeychainCredentialStore(keychain: keychain, service: testService + ".pending")
        let target = try host("localhost:8443")
        try store.put(CredentialEntry(host: target, username: "dummy-user", password: fixtureValue(1)))
        let rotation = Rotation(current: store, pending: pending)

        try rotation.start(host: target) { fixtureValue(2) }
        XCTAssertEqual(try store.get(host: target)?.password, fixtureValue(1))
        XCTAssertEqual(try store.list(), [target])
        XCTAssertEqual(try pending.list(), [target])

        try rotation.confirm(host: target)
        XCTAssertEqual(try store.get(host: target)?.password, fixtureValue(2))
        XCTAssertEqual(try pending.list(), [])
    }

    // 회전: 같은 호스트로 다시 등록하면 새 값만 남아야 낡은 암호가 입력되지 않는다.
    func test_같은_호스트로_다시_등록하면_새_값으로_바뀌고_항목은_하나다() throws {
        let key = try host("login.dev.example.com")
        try store.put(CredentialEntry(host: key, username: "old-user", password: fixtureValue(3)))
        try store.put(CredentialEntry(host: key, username: "new-user", password: fixtureValue(4)))
        XCTAssertEqual(try store.get(host: key), CredentialEntry(host: key, username: "new-user", password: fixtureValue(4)))
        XCTAssertEqual(try store.list(), [key])
    }

    // 없는 호스트는 값 없이 끝나야 선택기가 아무것도 입력하지 않는다.
    func test_없는_호스트를_꺼내면_항목이_없다() throws {
        XCTAssertNil(try store.get(host: try host("missing.example.com")))
        XCTAssertNoThrow(try store.delete(host: try host("missing.example.com")))
    }

    // 키체인 조회도 정확 일치여야 이웃 · 위 · 아래 · 피싱 호스트에 값이 가지 않는다.
    func test_키체인_조회는_정확히_같은_호스트만_찾는다() throws {
        try store.put(CredentialEntry(host: try host("login.dev.example.com"), username: "u", password: fixtureValue(1)))
        for raw in ["auth.dev.example.com", "dev.example.com", "a.login.dev.example.com", "login.dev.example.com.evil.com"] {
            XCTAssertNil(try store.get(host: try host(raw)), raw)
        }
    }

    // 접근 목록에 이 앱 하나만 있어야 다른 프로그램(에이전트 · 키체인 명령)이 읽을 때 확인을 묻는다.
    // 다시 등록해도 목록이 새로 잡혀야 한다.
    func test_항목의_신뢰_앱은_만든_프로그램_하나뿐이고_다시_등록해도_같다() throws {
        let key = try host("login.dev.example.com")
        try store.put(CredentialEntry(host: key, username: "u", password: fixtureValue(5)))
        try assertOnlyOwnTrusted(key)
        try store.put(CredentialEntry(host: key, username: "u", password: fixtureValue(6)))
        try assertOnlyOwnTrusted(key)
    }

    // 다른 프로그램이 신뢰 목록에 들어간 항목이 이미 있어도, 다시 등록하면 목록이 이 앱 하나로 돌아와야 한다.
    // 덮어쓰기(갱신)로는 기존 접근 목록이 그대로 남는다.
    func test_다른_프로그램을_신뢰하던_항목도_다시_등록하면_이_앱_하나로_돌아온다() throws {
        let key = try host("login.dev.example.com")
        var own: SecTrustedApplication?
        var other: SecTrustedApplication?
        XCTAssertEqual(SecTrustedApplicationCreateFromPath(nil, &own), errSecSuccess)
        XCTAssertEqual(SecTrustedApplicationCreateFromPath("/usr/bin/security", &other), errSecSuccess)
        var wideAccess: SecAccess?
        XCTAssertEqual(SecAccessCreate("wide" as CFString, [try XCTUnwrap(own), try XCTUnwrap(other)] as CFArray, &wideAccess), errSecSuccess)
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: testService,
            kSecAttrAccount as String: key.value,
            kSecValueData as String: try CredentialEntry(host: key, username: "u", password: fixtureValue(7)).payloadJSON(),
            kSecAttrAccess as String: try XCTUnwrap(wideAccess),
            kSecUseKeychain as String: keychain!,
            kSecUseDataProtectionKeychain as String: false,
        ]
        XCTAssertEqual(SecItemAdd(attributes as CFDictionary, nil), errSecSuccess)

        try store.put(CredentialEntry(host: key, username: "u", password: fixtureValue(5)))
        try assertOnlyOwnTrusted(key)
    }

    // 다른 프로그램의 대화상자는 키체인 암호를 요구해야 한다. 클릭 한 번(화면을 조작하는 에이전트 포함)으로 허용되지 않게 한다.
    func test_새_항목은_이_앱만_신뢰하고_다른_프로그램에는_암호를_요구한다() throws {
        let key = try host("login.dev.example.com")
        XCTAssertNil(try store.accessState(host: key))
        try store.put(CredentialEntry(host: key, username: "u", password: fixtureValue(8)))
        XCTAssertEqual(try store.accessState(host: key), .init(trustedApplications: 1, requiresPassphrase: true))
    }

    // 「항상 허용」으로 다른 프로그램이 신뢰 목록에 들어간 항목은 앱이 같은 값으로 다시 만들어 이 앱 하나로 되돌린다.
    func test_넓어진_접근_목록은_되돌리고_값은_그대로다() throws {
        let wide = try host("login.dev.example.com")
        let intact = try host("auth.dev.example.com")
        try store.put(CredentialEntry(host: intact, username: "u", password: fixtureValue(10)))
        try addWideItem(wide, password: fixtureValue(9))
        XCTAssertEqual(try store.accessState(host: wide)?.trustedApplications, 2)

        XCTAssertEqual(try store.repairWidenedAccess(), .init(widened: [wide], upgraded: []))
        XCTAssertEqual(try store.accessState(host: wide), .init(trustedApplications: 1, requiresPassphrase: true))
        XCTAssertEqual(try store.get(host: wide)?.password, fixtureValue(9))
        XCTAssertEqual(try store.list(), [intact, wide].sorted())
        XCTAssertEqual(try store.repairWidenedAccess(), .init())
    }

    // 이전 버전(0.2.0)이 만든 항목은 이 앱 하나만 신뢰하지만 암호 요구가 없다. 경고 없이 암호 요구로 올린다.
    func test_암호_요구만_빠진_이전_항목은_경고_없이_올린다() throws {
        let key = try host("login.dev.example.com")
        try addItem(key, password: fixtureValue(11), extraTrusted: nil)
        XCTAssertEqual(try store.accessState(host: key), .init(trustedApplications: 1, requiresPassphrase: false))
        XCTAssertEqual(try store.repairWidenedAccess(), .init(widened: [], upgraded: [key]))
        XCTAssertEqual(try store.accessState(host: key), .init(trustedApplications: 1, requiresPassphrase: true))
        XCTAssertEqual(try store.get(host: key)?.password, fixtureValue(11))
    }

    private func addWideItem(_ key: HostName, password: String) throws {
        try addItem(key, password: password, extraTrusted: "/usr/bin/security")
    }

    /// 암호 요구 없이 신뢰 앱 목록만 정한 항목을 직접 넣는다(이전 버전 · 넓어진 항목 재현용).
    private func addItem(_ key: HostName, password: String, extraTrusted: String?) throws {
        var own: SecTrustedApplication?
        XCTAssertEqual(SecTrustedApplicationCreateFromPath(nil, &own), errSecSuccess)
        var applications = [try XCTUnwrap(own)]
        if let extraTrusted {
            var other: SecTrustedApplication?
            XCTAssertEqual(SecTrustedApplicationCreateFromPath(extraTrusted, &other), errSecSuccess)
            applications.append(try XCTUnwrap(other))
        }
        var wideAccess: SecAccess?
        XCTAssertEqual(SecAccessCreate("wide" as CFString, applications as CFArray, &wideAccess), errSecSuccess)
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: testService,
            kSecAttrAccount as String: key.value,
            kSecValueData as String: try CredentialEntry(host: key, username: "u", password: password).payloadJSON(),
            kSecAttrAccess as String: try XCTUnwrap(wideAccess),
            kSecUseKeychain as String: keychain!,
            kSecUseDataProtectionKeychain as String: false,
        ]
        XCTAssertEqual(SecItemAdd(attributes as CFDictionary, nil), errSecSuccess)
    }

    private func assertOnlyOwnTrusted(_ key: HostName, file: StaticString = #filePath, line: UInt = #line) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: testService,
            kSecAttrAccount as String: key.value,
            kSecMatchSearchList as String: [keychain!],
            kSecUseDataProtectionKeychain as String: false,
            kSecReturnRef as String: true,
        ]
        var ref: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &ref), errSecSuccess, file: file, line: line)
        let item = ref as! SecKeychainItem
        var access: SecAccess?
        XCTAssertEqual(SecKeychainItemCopyAccess(item, &access), errSecSuccess, file: file, line: line)
        let decryptACLs = SecAccessCopyMatchingACLList(try XCTUnwrap(access), kSecACLAuthorizationDecrypt) as? [SecACL] ?? []
        XCTAssertFalse(decryptACLs.isEmpty, file: file, line: line)

        var own: SecTrustedApplication?
        XCTAssertEqual(SecTrustedApplicationCreateFromPath(nil, &own), errSecSuccess)
        var ownData: CFData?
        SecTrustedApplicationCopyData(try XCTUnwrap(own), &ownData)

        for acl in decryptACLs {
            var apps: CFArray?
            var description: CFString?
            var prompt = SecKeychainPromptSelector()
            XCTAssertEqual(SecACLCopyContents(acl, &apps, &description, &prompt), errSecSuccess, file: file, line: line)
            let trusted = try XCTUnwrap(apps as? [SecTrustedApplication], "신뢰 목록이 nil 이면 모든 앱 허용", file: file, line: line)
            XCTAssertEqual(trusted.count, 1, file: file, line: line)
            var data: CFData?
            SecTrustedApplicationCopyData(trusted[0], &data)
            XCTAssertEqual(data as Data?, ownData as Data?, file: file, line: line)
        }
    }
}

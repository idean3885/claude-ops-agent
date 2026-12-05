import Foundation
import Security
import PasswordsCore

/// 파일 기반 키체인에 둔 캐시. 항목마다 신뢰 앱 목록을 이 앱 자신 하나로 잡는다
/// (ADR-0051 「캐시 항목의 접근 목록에 이 앱만 둔다」).
/// 다른 프로그램이 읽으려 할 때 뜨는 대화상자는 키체인 암호를 요구하게 한다. 클릭 한 번으로는 허용되지 않는다.
/// 「항상 허용」 등으로 목록이 넓어진 항목은 repairWidenedAccess 가 이 앱 하나로 되돌린다.
public final class KeychainCredentialStore: CredentialStore {
    public static let defaultService = "ops-agent.menubar-passwords"

    public struct KeychainError: Error, Equatable {
        public let operation: String
        public let status: OSStatus
    }

    private let keychain: SecKeychain?
    private let service: String

    /// keychain 이 nil 이면 사용자 기본 키체인을 쓴다.
    public init(keychain: SecKeychain? = nil, service: String = KeychainCredentialStore.defaultService) {
        self.keychain = keychain
        self.service = service
    }

    public func list() throws -> [HostName] {
        var query = baseQuery()
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try check(status, "list")
        let rows = result as? [[String: Any]] ?? []
        return rows
            .compactMap { $0[kSecAttrAccount as String] as? String }
            .compactMap { try? HostName(normalizing: $0) }
            .sorted()
    }

    public func get(host: HostName) throws -> CredentialEntry? {
        var query = baseQuery()
        query[kSecAttrAccount as String] = host.value
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status, "get")
        guard let data = result as? Data else { throw KeychainError(operation: "get", status: errSecDecode) }
        return try CredentialEntry(host: host, payloadJSON: data)
    }

    /// 같은 키가 있으면 지우고 다시 만든다. 덮어쓰기로는 접근 목록이 새로 잡히지 않는다.
    public func put(_ entry: CredentialEntry) throws {
        try delete(host: entry.host)
        var attributes = baseAttributes()
        attributes[kSecAttrAccount as String] = entry.host.value
        attributes[kSecAttrLabel as String] = "\(service) \(entry.host.value)"
        attributes[kSecValueData as String] = try entry.payloadJSON()
        attributes[kSecAttrAccess as String] = try selfOnlyAccess(label: "\(service) \(entry.host.value)")
        if let keychain { attributes[kSecUseKeychain as String] = keychain }
        try check(SecItemAdd(attributes as CFDictionary, nil), "put")
    }

    public func delete(host: HostName) throws {
        var query = baseQuery()
        query[kSecAttrAccount as String] = host.value
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecItemNotFound { return }
        try check(status, "delete")
    }

    /// 항목의 복호화 접근 상태. 신뢰 앱 수(아무 앱이나 허용이면 -1)와, 다른 프로그램에 대화상자가 암호를 요구하는가.
    public struct AccessState: Equatable {
        public let trustedApplications: Int
        public let requiresPassphrase: Bool
        /// 이 앱 하나만 신뢰하고 암호를 요구하는 상태. 아니면 되돌릴 대상이다.
        public var isSelfOnly: Bool { trustedApplications == 1 && requiresPassphrase }
    }

    /// 값을 복호화하지 않고 접근 목록만 읽는다. 항목이 없으면 nil.
    public func accessState(host: HostName) throws -> AccessState? {
        var query = baseQuery()
        query[kSecAttrAccount as String] = host.value
        query[kSecReturnRef as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status, "acl-item")
        guard let item = result else { throw KeychainError(operation: "acl-item", status: errSecDecode) }
        var access: SecAccess?
        try check(SecKeychainItemCopyAccess(item as! SecKeychainItem, &access), "acl-access")
        guard let access else { throw KeychainError(operation: "acl-access", status: errSecParam) }
        var count = 0
        var passphrase = true
        let acls = try decryptACLs(access)
        if acls.isEmpty { passphrase = false }
        for acl in acls {
            var applications: CFArray?
            var description: CFString?
            var selector = SecKeychainPromptSelector()
            try check(SecACLCopyContents(acl, &applications, &description, &selector), "acl-contents")
            guard let applications else { return AccessState(trustedApplications: -1, requiresPassphrase: false) }
            count += CFArrayGetCount(applications)
            if !Self.requiresPassphrase(selector) { passphrase = false }
        }
        return AccessState(trustedApplications: count, requiresPassphrase: passphrase)
    }

    /// 접근 목록이 「이 앱 하나 · 암호 요구」가 아닌 항목을 같은 값으로 다시 만들어 되돌린다. 되돌린 호스트를 돌려준다.
    /// 이 앱은 신뢰 목록에 있으므로 값을 읽을 때 확인을 묻지 않는다.
    public func repairWidenedAccess() throws -> [HostName] {
        var repaired: [HostName] = []
        for host in try list() {
            guard let state = try accessState(host: host), !state.isSelfOnly else { continue }
            guard let entry = try get(host: host) else { continue }
            try put(entry)
            repaired.append(host)
        }
        return repaired
    }

    private func baseAttributes() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: false,
        ]
    }

    private func baseQuery() -> [String: Any] {
        var query = baseAttributes()
        if let keychain { query[kSecMatchSearchList as String] = [keychain] }
        return query
    }

    private func selfOnlyAccess(label: String) throws -> SecAccess {
        var ownApp: SecTrustedApplication?
        try check(SecTrustedApplicationCreateFromPath(nil, &ownApp), "trusted-app")
        guard let ownApp else { throw KeychainError(operation: "trusted-app", status: errSecParam) }
        var access: SecAccess?
        try check(SecAccessCreate(label as CFString, [ownApp] as CFArray, &access), "access")
        guard let access else { throw KeychainError(operation: "access", status: errSecParam) }
        // 복호화 항목에 「암호 다시 입력」을 켠다. 추가 전에 켜야 대화상자가 뜨지 않는다
        // (추가 뒤 접근 목록을 바꾸면 이 앱도 키체인 암호를 묻는다. 실측 2026-12-06).
        for acl in try decryptACLs(access) {
            var applications: CFArray?
            var description: CFString?
            var selector = SecKeychainPromptSelector()
            try check(SecACLCopyContents(acl, &applications, &description, &selector), "acl-contents")
            selector.insert(.requirePassphase)
            try check(SecACLSetContents(acl, applications, description ?? label as CFString, selector), "acl-set")
        }
        return access
    }

    /// 저장된 항목에서 다시 읽으면 「암호 다시 입력」 비트가 0x0100 자리로 돌아온다(추가 전 SecAccess 에서는 0x0001).
    /// 켜지 않은 항목은 둘 다 0 이다 (실측 2026-12-06, macOS 26.5.1).
    static func requiresPassphrase(_ selector: SecKeychainPromptSelector) -> Bool {
        selector.rawValue & 0x0101 != 0
    }

    private func decryptACLs(_ access: SecAccess) throws -> [SecACL] {
        var lists: CFArray?
        try check(SecAccessCopyACLList(access, &lists), "acl-list")
        return ((lists as? [Any]) ?? []).compactMap { item -> SecACL? in
            let acl = item as! SecACL
            let authorizations = SecACLCopyAuthorizations(acl) as? [String] ?? []
            let decrypts = authorizations.contains(kSecACLAuthorizationDecrypt as String)
                || authorizations.contains(kSecACLAuthorizationAny as String)
            return decrypts ? acl : nil
        }
    }

    private func check(_ status: OSStatus, _ operation: String) throws {
        guard status == errSecSuccess else { throw KeychainError(operation: operation, status: status) }
    }
}

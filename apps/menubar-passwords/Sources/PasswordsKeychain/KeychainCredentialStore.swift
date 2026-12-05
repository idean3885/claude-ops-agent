import Foundation
import Security
import PasswordsCore

/// 파일 기반 키체인에 둔 캐시. 항목마다 신뢰 앱 목록을 이 앱 자신 하나로 잡는다
/// (ADR-0051 「캐시 항목의 접근 목록에 이 앱만 둔다」).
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
        return access
    }

    private func check(_ status: OSStatus, _ operation: String) throws {
        guard status == errSecSuccess else { throw KeychainError(operation: operation, status: status) }
    }
}

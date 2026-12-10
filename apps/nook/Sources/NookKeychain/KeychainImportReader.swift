import Foundation
import Security
import NookCore

/// 이관이 키체인 일반 암호 항목을 읽는 자리 (#1469). 다른 프로그램이 만든 항목도 읽으므로 쓰기 · 지우기는 두지 않는다.
/// 키 이름 목록은 속성만 읽어 대화상자가 뜨지 않고, 값은 항목마다 macOS 키체인 확인 대화상자가 뜰 수 있다.
public final class KeychainImportReader: KeychainItemSource {
    private let keychain: SecKeychain?

    /// keychain 이 nil 이면 사용자 키체인 검색 목록을 쓴다.
    public init(keychain: SecKeychain? = nil) {
        self.keychain = keychain
    }

    public func accountNames(service: String) throws -> [String] {
        var query = baseQuery(service)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw KeychainReadFailure(status: status) }
        let rows = result as? [[String: Any]] ?? []
        return Array(Set(rows.compactMap { $0[kSecAttrAccount as String] as? String })).sorted()
    }

    public func secretData(service: String, account: String) throws -> Data {
        var query = baseQuery(service)
        query[kSecAttrAccount as String] = account
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { throw KeychainReadFailure(status: status) }
        guard let data = result as? Data else { throw KeychainReadFailure(status: errSecDecode) }
        return data
    }

    private func baseQuery(_ service: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: false,
        ]
        if let keychain { query[kSecMatchSearchList as String] = [keychain] }
        return query
    }
}

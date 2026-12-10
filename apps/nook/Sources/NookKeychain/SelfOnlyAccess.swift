import Foundation
import Security

/// 「이 앱 하나만 신뢰 + 다른 프로그램에는 키체인 암호 요구」 접근 목록 (ADR-0051).
/// 옛 항목 저장(KeychainCredentialStore)이 쓴다.
enum SelfOnlyAccess {
    typealias KeychainError = KeychainCredentialStore.KeychainError

    static func make(label: String) throws -> SecAccess {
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

    static func decryptACLs(_ access: SecAccess) throws -> [SecACL] {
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

    static func check(_ status: OSStatus, _ operation: String) throws {
        guard status == errSecSuccess else { throw KeychainError(operation: operation, status: status) }
    }
}

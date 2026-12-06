import Foundation
import Security
import PasswordsCore

/// 항목의 파티션 목록 (#1427).
/// macOS 는 파일 기반 키체인 항목마다 읽을 수 있는 서명 단위를 파티션으로 적는다. 팀 ID 가 없는 서명은
/// 빌드 지문(cdhash)이 파티션이라, 같은 인증서로 다시 빌드해도 지문이 바뀌어 항목을 처음 읽을 때 키체인 암호를 묻는다.
/// 업데이트 뒤 한 번, 사람이 넣은 키체인 암호로 모든 항목의 파티션을 새 빌드 지문 하나로 옮긴다.
extension KeychainCredentialStore {
    /// 이 프로세스의 파티션 이름. 팀 ID 가 있으면 `teamid:`, 없으면 `cdhash:` 다.
    public static func ownPartition() throws -> String {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { throw PartitionError.ownSignature }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { throw PartitionError.ownSignature }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { throw PartitionError.ownSignature }
        if let team = dict[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty { return "teamid:\(team)" }
        guard let unique = dict[kSecCodeInfoUnique as String] as? Data else { throw PartitionError.ownSignature }
        return "cdhash:" + unique.map { String(format: "%02x", $0) }.joined()
    }

    public enum PartitionError: Error, Equatable {
        case ownSignature
        case noPartitionACL
        /// 키체인 암호로 접근 목록을 바꾸는 함수를 찾지 못했다.
        case unavailable
    }

    /// 키체인 암호로 항목의 접근 목록을 바꾸는 Security 함수. 공개 헤더에는 없고 `security
    /// set-generic-password-partition-list` 가 쓰는 함수라, 실행 중에 찾는다. 없으면 바꾸지 않는다.
    private typealias SetAccessWithPassword = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UInt32, UnsafeRawPointer) -> OSStatus
    private static let setAccessWithPassword: SetAccessWithPassword? = {
        guard let handle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW),
              let symbol = dlsym(handle, "SecKeychainItemSetAccessWithPassword") else { return nil }
        return unsafeBitCast(symbol, to: SetAccessWithPassword.self)
    }()

    /// 항목의 파티션 목록. 읽기만 하므로 키체인 암호를 묻지 않는다.
    public func partitions(host: HostName) throws -> [String] {
        let (_, access) = try itemAccess(host: host)
        guard let acl = partitionACL(access) else { return [] }
        return Self.decodePartitions(description(of: acl))
    }

    /// 파티션이 정확히 `partition` 하나가 아닌 항목.
    public func hostsNeedingPartition(_ partition: String) throws -> [HostName] {
        try list().filter { try partitions(host: $0) != [partition] }
    }

    /// 항목의 파티션을 `partition` 하나로 바꾼다. 키체인 암호가 틀리면 바꾸지 않고 던진다. 값은 건드리지 않는다.
    public func setPartition(_ partition: String, host: HostName, keychainPassword: String) throws {
        let (item, access) = try itemAccess(host: host)
        let encoded = try Self.encodePartitions([partition])
        if let acl = partitionACL(access) {
            var applications: CFArray?
            var current: CFString?
            var selector = SecKeychainPromptSelector()
            try verify(SecACLCopyContents(acl, &applications, &current, &selector), "partition-contents")
            try verify(SecACLSetContents(acl, applications, encoded as CFString, selector), "partition-set")
        } else {
            // 파티션 ACL 이 없는 항목(만든 프로그램에 따라 없다)은 새로 둔다. security 의 파티션 명령과 같은 동작이다.
            var acl: SecACL?
            try verify(SecACLCreateWithSimpleContents(access, nil, encoded as CFString, [], &acl), "partition-create")
            guard let acl else { throw PartitionError.noPartitionACL }
            try verify(SecACLUpdateAuthorizations(acl, ["ACLAuthorizationPartitionID"] as CFArray), "partition-auth")
        }
        guard let setAccess = Self.setAccessWithPassword else { throw PartitionError.unavailable }
        let status = keychainPassword.withCString { pointer in
            setAccess(Unmanaged.passUnretained(item).toOpaque(), Unmanaged.passUnretained(access).toOpaque(),
                      UInt32(strlen(pointer)), pointer)
        }
        try verify(status, "partition-write")
    }

    static func decodePartitions(_ hex: String) -> [String] {
        guard let data = Data(hex: hex),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let list = plist["Partitions"] as? [String] else { return [] }
        return list
    }

    static func encodePartitions(_ partitions: [String]) throws -> String {
        let data = try PropertyListSerialization.data(fromPropertyList: ["Partitions": partitions], format: .xml, options: 0)
        return data.map { String(format: "%02x", $0) }.joined()
    }

    private func itemAccess(host: HostName) throws -> (SecKeychainItem, SecAccess) {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: host.value,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if let keychainRef { query[kSecMatchSearchList as String] = [keychainRef] }
        var result: CFTypeRef?
        try verify(SecItemCopyMatching(query as CFDictionary, &result), "partition-item")
        guard let result else { throw KeychainError(operation: "partition-item", status: errSecItemNotFound) }
        let item = result as! SecKeychainItem
        var access: SecAccess?
        try verify(SecKeychainItemCopyAccess(item, &access), "partition-access")
        guard let access else { throw KeychainError(operation: "partition-access", status: errSecParam) }
        return (item, access)
    }

    private func partitionACL(_ access: SecAccess) -> SecACL? {
        var lists: CFArray?
        guard SecAccessCopyACLList(access, &lists) == errSecSuccess else { return nil }
        for case let acl as SecACL in (lists as [AnyObject]? ?? []) {
            let authorizations = SecACLCopyAuthorizations(acl) as? [String] ?? []
            if authorizations.contains("ACLAuthorizationPartitionID") { return acl }
        }
        return nil
    }

    private func description(of acl: SecACL) -> String {
        var applications: CFArray?
        var text: CFString?
        var selector = SecKeychainPromptSelector()
        _ = SecACLCopyContents(acl, &applications, &text, &selector)
        return (text as String?) ?? ""
    }

    private func verify(_ status: OSStatus, _ operation: String) throws {
        guard status == errSecSuccess else { throw KeychainError(operation: operation, status: status) }
    }
}

private extension Data {
    init?(hex: String) {
        guard hex.count % 2 == 0 else { return nil }
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        self = data
    }
}

import Foundation

/// 암호 회전 (#1422). 새 암호는 보류 저장소에 두고, 사람이 웹에서 바꾼 뒤 확정하면 항목의 암호가 된다.
/// 확정 전까지 항목의 지금 암호는 바뀌지 않는다. 웹 변경이 실패하면 취소해 보류만 지운다.
public struct Rotation {
    public enum Failure: Error, Equatable {
        /// 회전할 항목이 없다.
        case notRegistered
        /// 확정 · 다시 복사할 보류 암호가 없다.
        case noPending
    }

    private let current: CredentialStore
    private let pending: CredentialStore

    public init(current: CredentialStore, pending: CredentialStore) {
        self.current = current
        self.pending = pending
    }

    /// 새 암호를 만들어 보류에 두고 그 값을 돌려준다. 이미 보류 중이면 새 값으로 바꾼다.
    @discardableResult
    public func start(host: HostName, generate: () -> String = { PasswordGenerator.make() }) throws -> String {
        guard let entry = try current.get(host: host) else { throw Failure.notRegistered }
        let password = generate()
        try pending.put(CredentialEntry(host: host, username: entry.username, password: password))
        return password
    }

    /// 보류 암호. 다시 복사할 때 쓴다.
    public func pendingPassword(host: HostName) throws -> String {
        guard let entry = try pending.get(host: host) else { throw Failure.noPending }
        return entry.password
    }

    /// 보류 암호를 항목의 암호로 바꾸고 보류를 지운다. 아이디는 지금 항목의 값을 그대로 쓴다.
    public func confirm(host: HostName) throws {
        guard let proposed = try pending.get(host: host) else { throw Failure.noPending }
        guard let entry = try current.get(host: host) else { throw Failure.notRegistered }
        try current.put(CredentialEntry(host: host, username: entry.username, password: proposed.password))
        try pending.delete(host: host)
    }

    /// 보류만 지운다. 항목은 그대로다.
    public func cancel(host: HostName) throws {
        try pending.delete(host: host)
    }

    public func pendingHosts() throws -> [HostName] {
        try pending.list()
    }
}

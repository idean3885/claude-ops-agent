/// 자격 저장소. list 는 호스트 목록만 돌려주고 값은 get 으로만 꺼낸다.
public protocol CredentialStore {
    func list() throws -> [HostName]
    func get(host: HostName) throws -> CredentialEntry?
    func put(_ entry: CredentialEntry) throws
    func delete(host: HostName) throws
}

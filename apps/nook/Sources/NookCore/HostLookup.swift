/// 정확 일치 조회. 형제 · 상위 · 하위 호스트와 접미사가 같은 호스트는 일치하지 않는다
/// (ADR-0051 「키는 정규화한 호스트 이름의 정확 일치로 찾는다」).
public enum HostLookup {
    public static func match(_ requested: HostName, in registered: [HostName]) -> HostName? {
        registered.first { $0.value == requested.value }
    }

    public static func entry(forRawHost raw: String, in store: CredentialStore) throws -> CredentialEntry? {
        let host = try HostName(normalizing: raw)
        guard let found = match(host, in: try store.list()) else { return nil }
        return try store.get(host: found)
    }
}

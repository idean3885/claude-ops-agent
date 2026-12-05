import XCTest
@testable import PasswordsCore

/// 탭 · 선택한 호스트로 항목을 찾는 자리. 정확히 같은 호스트만 값을 받는다.
final class HostLookupTests: XCTestCase {
    private let registered = ["login.dev.example.com", "dev.example.com"].map { try! HostName(normalizing: $0) }

    // 같은 호스트(대소문자 · 끝 점 차이만 있는)는 그 항목을 받아야 단축키 · 채우기가 쓸모 있다.
    func test_정규화가_같은_호스트는_그_항목과_일치한다() throws {
        let found = HostLookup.match(try HostName(normalizing: "LOGIN.dev.example.com."), in: registered)
        XCTAssertEqual(found?.value, "login.dev.example.com")
    }

    // 서브도메인마다 암호가 다르다. 이웃 · 위 · 아래 호스트에 값이 가면 다른 서비스 암호가 새고,
    // 접미사가 같은 피싱 호스트에 가면 공격자가 값을 받는다.
    func test_형제_상위_하위_접미사피싱_호스트는_일치하지_않는다() throws {
        for raw in [
            "auth.dev.example.com",               // 형제
            "example.com",                        // 상위
            "a.login.dev.example.com",            // 하위
            "login.dev.example.com.evil.com",     // 접미사 피싱
            "evil-login.dev.example.com",         // 앞에 붙인 피싱
            "xlogin.dev.example.com",
        ] {
            XCTAssertNil(HostLookup.match(try HostName(normalizing: raw), in: registered), raw)
        }
    }

    // 저장소를 거치는 조회도 같은 규칙이어야 크롬 채우기 · 단축키가 같은 값을 받는다.
    func test_저장소_조회는_정확히_같은_호스트의_항목만_돌려준다() throws {
        let store = InMemoryStore()
        try store.put(CredentialEntry(host: registered[0], username: "u", password: fixtureValue(1)))
        XCTAssertEqual(try HostLookup.entry(forRawHost: "Login.Dev.Example.com", in: store)?.username, "u")
        XCTAssertNil(try HostLookup.entry(forRawHost: "login.dev.example.com.evil.com", in: store))
        XCTAssertNil(try HostLookup.entry(forRawHost: "dev.example.com", in: store))
    }
}

/// 저장소 계약만 쓰는 테스트용 저장소.
final class InMemoryStore: CredentialStore {
    private var entries: [HostName: CredentialEntry] = [:]
    func list() throws -> [HostName] { entries.keys.sorted() }
    func get(host: HostName) throws -> CredentialEntry? { entries[host] }
    func put(_ entry: CredentialEntry) throws { entries[entry.host] = entry }
    func delete(host: HostName) throws { entries[host] = nil }
}

import XCTest
@testable import PasswordsCore

/// 등록 윈도우 · 크롬 탭에서 들어온 호스트 문자열이 항목 키가 되는 자리.
final class HostNameTests: XCTestCase {
    // 사람이 대문자 · 끝 점 · 앞뒤 공백을 섞어 넣어도 같은 항목을 가리켜야 서브도메인 항목이 둘로 갈리지 않는다.
    func test_대소문자_끝점_앞뒤공백이_섞인_입력은_같은_키가_된다() throws {
        XCTAssertEqual(try HostName(normalizing: "  Login.Dev.Example.COM.  ").value, "login.dev.example.com")
        XCTAssertEqual(try HostName(normalizing: "login.dev.example.com").value, "login.dev.example.com")
    }

    // 비ASCII 호스트는 등록하지 않는다(ADR 정규화). 모양이 같은 다른 글자로 피싱 호스트가 키가 되는 것을 막는다.
    func test_비ASCII_호스트는_등록하지_않는다() {
        assertRejected("lоgin.example.com", .nonASCII)   // 키릴 о
        assertRejected("로그인.example.com", .nonASCII)
    }

    // 키가 없는 항목이 생기면 어떤 탭과도 대응하지 않는다.
    func test_빈_입력은_거부한다() {
        assertRejected("", .empty)
        assertRejected("   ", .empty)
        assertRejected(".", .empty)
    }

    // 호스트 이름이 아닌 문자열(주소 전체 · 경로)이 키가 되면 탭 호스트와 정확 일치가 깨진다.
    func test_공백_스킴_경로가_섞인_입력은_거부한다() {
        assertRejected("login dev.example.com", .containsWhitespace)
        assertRejected("login\tdev.example.com", .containsWhitespace)
        assertRejected("https://login.dev.example.com", .containsScheme)
        assertRejected("login.dev.example.com/signin", .containsPath)
    }

    // 포트 포워딩한 로컬 서비스는 호스트가 모두 localhost 라 포트로만 구분된다 (#1416).
    func test_포트가_붙으면_호스트와_포트가_함께_키가_된다() throws {
        let entry = try HostName(normalizing: " LocalHost:08443 ")
        XCTAssertEqual(entry.value, "localhost:8443")
        XCTAssertEqual(entry.host, "localhost")
        XCTAssertEqual(entry.port, 8443)
        XCTAssertNil(try HostName(normalizing: "localhost").port)
        XCTAssertEqual(try HostName(normalizing: "login.dev.example.com.:1").value, "login.dev.example.com:1")
        XCTAssertEqual(try HostName(normalizing: "localhost:65535").port, 65535)
    }

    // 포트 칸이 비거나 범위 밖이거나 콜론이 여럿(IPv6 · 사용자 정보)이면 어떤 서비스와도 대응하지 않는 키가 된다.
    func test_범위_밖이거나_모양이_틀린_포트는_거부한다() {
        assertRejected("localhost:", .invalidPort)
        assertRejected("localhost:0", .invalidPort)
        assertRejected("localhost:65536", .invalidPort)
        assertRejected("localhost:000008443", .invalidPort)
        assertRejected("localhost:84a3", .invalidPort)
        assertRejected("localhost:+443", .invalidPort)
        assertRejected("localhost:8443:1", .invalidPort)
        assertRejected("::1", .invalidPort)
        assertRejected("user:secret@localhost", .invalidPort)
        assertRejected(":8443", .empty)
    }

    // 기본 포트를 추정하면 다른 서비스의 암호가 나간다. 포트까지 같아야 일치한다.
    func test_포트가_다르면_다른_항목이다() throws {
        let registered = [try HostName(normalizing: "localhost:8443"), try HostName(normalizing: "example.com")]
        XCTAssertEqual(HostLookup.match(try HostName(normalizing: "localhost:8443"), in: registered)?.value, "localhost:8443")
        XCTAssertNil(HostLookup.match(try HostName(normalizing: "localhost"), in: registered))
        XCTAssertNil(HostLookup.match(try HostName(normalizing: "localhost:9443"), in: registered))
        XCTAssertNil(HostLookup.match(try HostName(normalizing: "example.com:443"), in: registered))
    }

    // 호스트 이름 규칙 밖의 글자 · 빈 라벨이 키가 되면 탭 호스트와 같아질 수 없는 항목이 생기거나, 사용자 정보가 붙은 주소가 키가 된다.
    func test_호스트_이름_규칙_밖의_입력은_거부한다() {
        assertRejected("user@login.example.com", .invalidLabel)
        assertRejected("login.example.com?x=1", .invalidLabel)
        assertRejected("login.example.com#top", .invalidLabel)
        assertRejected("login_dev.example.com", .invalidLabel)
        assertRejected(".login.example.com", .invalidLabel)
        assertRejected("login..example.com", .invalidLabel)
        assertRejected("login.example.com..", .invalidLabel)
        assertRejected("-login.example.com", .invalidLabel)
        assertRejected("login-.example.com", .invalidLabel)
        assertRejected(String(repeating: "a", count: 64) + ".example.com", .invalidLabel)
        // 전체 길이 경계: 라벨은 모두 63자 이하. 253자는 받고 254자는 거부한다 (63 × 3 + 점 3 + 마지막 라벨 61 · 62자)
        let longLabel = String(repeating: "a", count: 63)
        let at253 = [longLabel, longLabel, longLabel, String(repeating: "b", count: 61)].joined(separator: ".")
        let at254 = [longLabel, longLabel, longLabel, String(repeating: "b", count: 62)].joined(separator: ".")
        XCTAssertEqual(at253.count, 253)
        XCTAssertEqual(at254.count, 254)
        XCTAssertEqual(try HostName(normalizing: at253).value, at253)
        assertRejected(at254, .invalidLabel)
        XCTAssertEqual(try HostName(normalizing: "login-1.dev2.example.com").value, "login-1.dev2.example.com")
    }

    // 실측 하위 명령은 앱 자신이라 확인 없이 쓰고 지운다. 진짜 항목에 닿지 않도록 .invalid 이름만 받는다.
    func test_실측_예약_이름은_invalid_최상위_도메인뿐이다() throws {
        XCTAssertTrue(try HostName(normalizing: "measure.invalid").isMeasurementReserved)
        XCTAssertTrue(try HostName(normalizing: "invalid").isMeasurementReserved)
        // 포트가 붙어도 호스트로 판정한다 (#1416).
        XCTAssertTrue(try HostName(normalizing: "measure.invalid:8443").isMeasurementReserved)
        XCTAssertFalse(try HostName(normalizing: "login.example.com:8443").isMeasurementReserved)
        for raw in ["login.dev.example.com", "invalid.example.com", "measureinvalid", "login.invalid.example.com"] {
            XCTAssertFalse(try HostName(normalizing: raw).isMeasurementReserved, raw)
        }
    }

    private func assertRejected(_ raw: String, _ expected: HostName.Rejection, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try HostName(normalizing: raw), file: file, line: line) { error in
            XCTAssertEqual(error as? HostName.Rejection, expected, file: file, line: line)
        }
    }
}

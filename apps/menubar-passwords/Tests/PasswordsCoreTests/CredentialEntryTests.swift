import XCTest
@testable import PasswordsCore

/// 항목이 로그 · 오류 메시지 · 디버거 출력에 실리는 자리. 값이 문자열로 새지 않아야 한다.
final class CredentialEntryTests: XCTestCase {
    private let username = "dummy-user-7f3a"
    private let password = fixtureValue(90)

    private func entry() throws -> CredentialEntry {
        CredentialEntry(host: try HostName(normalizing: "login.dev.example.com"), username: username, password: password)
    }

    // 실수로 항목을 문자열 보간 · print · dump 해도 로그 파일에 값이 남지 않아야 한다(ADR 「값을 로그에 남기지 않는다」).
    func test_항목을_문자열로_바꿔도_아이디와_암호가_나오지_않는다() throws {
        let e = try entry()
        var dumped = ""
        dump(e, to: &dumped)
        for output in ["\(e)", String(describing: e), String(reflecting: e), e.description, e.debugDescription, dumped] {
            XCTAssertFalse(output.contains(password), output)
            XCTAssertFalse(output.contains(username), output)
            XCTAssertTrue(output.contains("login.dev.example.com"), output)
        }
    }

    // 저장 데이터에는 값이 있어야 다시 꺼내 입력할 수 있다.
    func test_저장_데이터는_아이디와_암호를_담고_그대로_되살린다() throws {
        let e = try entry()
        let data = try e.payloadJSON()
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        XCTAssertEqual(json, ["username": username, "password": password])
        XCTAssertEqual(try CredentialEntry(host: e.host, payloadJSON: data), e)
    }
}

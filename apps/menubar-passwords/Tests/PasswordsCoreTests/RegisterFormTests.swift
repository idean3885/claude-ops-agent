import XCTest
@testable import PasswordsCore

/// 호스트 줄의 교체는 등록 화면을 그 호스트 · 지금 아이디로 채워 연다 (#1426).
final class RegisterFormTests: XCTestCase {
    func test_교체는_호스트를_고정하고_아이디를_채운다() throws {
        let form = RegisterForm.replacing(host: try HostName(normalizing: "argocd.a.localhost:18440"), username: "admin")
        XCTAssertEqual(form.host, "argocd.a.localhost:18440")
        XCTAssertFalse(form.hostEditable)
        XCTAssertEqual(form.username, "admin")
        XCTAssertEqual(form.title, "아이디 · 암호 교체")
    }

    func test_새_등록은_빈_칸으로_연다() {
        XCTAssertEqual(RegisterForm.new.host, "")
        XCTAssertTrue(RegisterForm.new.hostEditable)
        XCTAssertEqual(RegisterForm.new.username, "")
    }

    // 폼은 암호를 담지 않는다. 암호 칸은 언제 열어도 비어 있어 지금 암호가 화면에 나오지 않는다.
    func test_폼에는_암호_칸이_없다() {
        let labels = Mirror(reflecting: RegisterForm.new).children.compactMap(\.label)
        XCTAssertEqual(Set(labels), ["title", "host", "hostEditable", "username"])
    }
}

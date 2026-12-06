import Foundation

/// 등록 화면을 열 때 채울 값 (#1426). 암호는 담지 않는다. 암호 칸은 언제 열어도 비어 있다.
public struct RegisterForm: Equatable {
    public let title: String
    public let host: String
    /// 교체할 때는 호스트를 바꿀 수 없다. 바꾸면 교체가 아니라 다른 항목 등록이 된다.
    public let hostEditable: Bool
    public let username: String

    /// 「항목 등록…」: 빈 칸으로 연다.
    public static let new = RegisterForm(title: "항목 등록", host: "", hostEditable: true, username: "")

    /// 호스트 줄의 교체: 잘못 입력했거나 다른 사람이 웹에서 바꾼 암호를 넣는다. 아이디는 지금 값을 채운다.
    public static func replacing(host: HostName, username: String) -> RegisterForm {
        RegisterForm(title: "아이디 · 암호 교체", host: host.value, hostEditable: false, username: username)
    }
}

import Foundation

/// 항목 선택 창에서 키가 하는 일 (#1421).
public enum PickerAction: Equatable {
    /// 고른 항목의 아이디 · 암호를 입력한다.
    case typeLogin
    case close
    case move(Int)
    /// 검색 칸이 그대로 처리한다(타이핑 검색).
    case none
}

/// 항목 선택 창의 조작 흐름 (#1421).
/// 동작은 「아이디 → Tab → 암호」 입력 하나다. 앱은 로그인 칸을 알아보지 못하고 커서 자리에 입력하므로,
/// 동작을 둘로 나누면 사람이 화면마다 골라야 한다. 수정 키(Shift)로 나누던 「암호만」은 화면에 드러나지 않아 없앴다.
public enum PickerFlow {
    public enum Step: Equatable {
        case text(String)
        case tab
    }

    /// 검색 칸이 받은 표준 동작 이름 → 할 일. 수정 키는 보지 않는다.
    public static func action(for selector: String) -> PickerAction {
        switch selector {
        case "insertNewline:", "insertLineBreak:", "insertNewlineIgnoringFieldEditor:": return .typeLogin
        case "cancelOperation:": return .close
        case "moveDown:": return .move(1)
        case "moveUp:": return .move(-1)
        default: return .none
        }
    }

    /// 입력 순서. 계정을 바꿔 들어갈 수 있게 아이디부터 채운다.
    public static func loginSteps(_ entry: CredentialEntry) -> [Step] {
        [.text(entry.username), .tab, .text(entry.password)]
    }
}

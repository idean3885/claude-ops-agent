import Foundation

/// 편집 메뉴 항목 하나. 상단 바 전용 앱은 메뉴 막대가 보이지 않아도, 편집 단축키는 메인 메뉴의 키 할당을
/// 거쳐야 입력칸에 닿는다. 메뉴가 없으면 등록 화면에서 붙여넣기가 되지 않는다 (#1415).
public struct EditCommand: Equatable {
    public let title: String
    /// 응답 체인으로 보내는 표준 동작 이름. 앱이 클립보드를 직접 다루지 않는다.
    /// 복사 · 오려두기도 둔다: 메모 · 계정 같은 보이는 값을 사람이 옮길 수 있어야 한다 (#1552).
    /// 가린 비밀 칸(SecureField)은 macOS 가 복사 · 오려두기를 받지 않아, 비밀 값이 단축키로 클립보드에 나가지 않는다.
    public let action: String
    public let key: String
    public let shift: Bool
}

public enum EditCommands {
    public static let all: [EditCommand] = [
        EditCommand(title: "실행 취소", action: "undo:", key: "z", shift: false),
        EditCommand(title: "실행 복귀", action: "redo:", key: "z", shift: true),
        EditCommand(title: "오려두기", action: "cut:", key: "x", shift: false),
        EditCommand(title: "복사", action: "copy:", key: "c", shift: false),
        EditCommand(title: "붙여넣기", action: "paste:", key: "v", shift: false),
        EditCommand(title: "전체 선택", action: "selectAll:", key: "a", shift: false),
    ]
}

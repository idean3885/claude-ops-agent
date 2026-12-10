import Foundation

/// 편집 메뉴 항목 하나. 상단 바 전용 앱은 메뉴 막대가 보이지 않아도, 편집 단축키는 메인 메뉴의 키 할당을
/// 거쳐야 입력칸에 닿는다. 메뉴가 없으면 등록 화면에서 붙여넣기가 되지 않는다 (#1415).
public struct EditCommand: Equatable {
    public let title: String
    /// 응답 체인으로 보내는 표준 동작 이름. 앱이 클립보드를 직접 다루지 않는다.
    /// 복사 · 오려두기는 두지 않는다. 클립보드로 나가는 길을 만들지 않는다 (ADR-0051).
    public let action: String
    public let key: String
    public let shift: Bool
}

public enum EditCommands {
    public static let all: [EditCommand] = [
        EditCommand(title: "실행 취소", action: "undo:", key: "z", shift: false),
        EditCommand(title: "실행 복귀", action: "redo:", key: "z", shift: true),
        EditCommand(title: "붙여넣기", action: "paste:", key: "v", shift: false),
        EditCommand(title: "전체 선택", action: "selectAll:", key: "a", shift: false),
    ]
}

/// 동작 아이콘 토큰. 같은 동작은 모든 화면에서 같은 그림으로 보인다. 값은 SF Symbols 이름이고, 화면 코드는 이 이름만 쓴다.
public enum ActionIcon: String, CaseIterable {
    /// 항목의 값을 바로 전에 쓰던 앱의 입력란에 입력한다.
    case input = "keyboard"
    /// 항목의 상세(필드별 복사 · 「수정」)를 연다 (#1552). 정보 아이콘(ⓘ)은 설명만 보이는 것으로 읽혀, 고칠 수 있음을 보이는 네모+연필이다.
    case detail = "square.and.pencil"
    case delete = "trash"
    /// 삭제 예정을 푼다. 「삭제」와 같은 자리에 선다.
    case restore = "arrow.uturn.backward"
    case settings = "gearshape"
    /// 새 버전이 나왔는지 지금 확인한다 (#1562).
    case refresh = "arrow.clockwise"
    /// 금고 잠금 상태 (#1552). 아이콘은 지금 상태를 보이고, 누르면 반대 상태로 간다(핀과 같은 토글).
    /// 잠긴 동안은 닫힌 자물쇠 → 누르면 승인 뒤 풀린다. 풀린 동안은 열린 자물쇠 → 누르면 잠근다.
    case locked = "lock"
    case unlocked = "lock.open"
    case add = "plus"
    /// 저장하기 전에 담아 둔 줄을 뺀다. 저장된 것은 지우지 않는다.
    case remove = "xmark"
    case back = "chevron.left"
    case moveUp = "chevron.up"
    case moveDown = "chevron.down"
    case generate = "wand.and.stars"
    /// 가린 값을 보이게 하거나 다시 가린다.
    case reveal = "eye"
    case hide = "eye.slash"
    /// 화면 영역을 고정하거나 푼다 (#1552). 고정된 동안은 채운 핀이 보이고, 누르면 푼다.
    case pin = "pin"
    case unpin = "pin.fill"
    /// 메뉴 막대에 보일 항목의 체크 (#1562). 켜면 채운 체크다.
    case checked = "checkmark.square.fill"
    case unchecked = "square"
}

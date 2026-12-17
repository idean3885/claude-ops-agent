/// 동작 아이콘 토큰. 같은 동작은 모든 화면에서 같은 그림으로 보인다. 값은 SF Symbols 이름이고, 화면 코드는 이 이름만 쓴다.
public enum ActionIcon: String, CaseIterable {
    /// 항목의 값을 바로 전에 쓰던 앱의 입력란에 입력한다.
    case input = "keyboard"
    case delete = "trash"
    /// 삭제 예정을 푼다. 「삭제」와 같은 자리에 선다.
    case restore = "arrow.uturn.backward"
    case settings = "gearshape"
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
}

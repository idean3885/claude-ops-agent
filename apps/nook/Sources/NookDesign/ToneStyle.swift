/// Nook 전체의 톤 (#1571). 블로그 사이드바의 세 색(민트 → 라벤더 → 피치)이고, 앱 아이콘의 바탕(AppIconStyle)과 같은 계열이다.
/// 윈도우 · 팝오버의 유리 바탕에 비스듬히 깐다. 화면마다 색을 따로 두지 않는다.
public enum ToneStyle {
    public static let light: [UInt32] = [0xCFE8DF, 0xDADAF0, 0xF1DFD0]
    /// 블로그에는 밝은 화면만 있다. 같은 세 색의 밝기만 낮춘다.
    public static let dark: [UInt32] = [0x1E332C, 0x26263A, 0x382B22]
    /// 톤을 덮는 정도. 나머지는 뒤 화면이 흐리게 비친다. 낮추면 뒤 화면의 색에 따라 글자가 읽기 어려워진다.
    public static let opacity: Double = 0.78
    /// 캡처 도구 막대의 회색에 더하는 라벤더(빨강 · 초록 · 파랑 배율). 무엇을 찍든 아이콘이 또렷해야 해서 색은 옅게만 넣는다.
    public static let toolbarTint: (red: Double, green: Double, blue: Double) = (0.98, 0.98, 1.05)
}

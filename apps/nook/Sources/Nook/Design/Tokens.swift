import SwiftUI

/// 화면 디자인 토큰 (#1474). 화면 코드는 여백 · 간격 · 모서리 · 글꼴 · 색을 여기 이름으로만 쓴다.
/// 숫자를 화면 코드에 직접 쓰면 selftest-nook.sh 가 실패한다. 값을 바꾸면 모든 화면이 함께 바뀐다.

/// 여백과 간격. 작은 것부터 쓰임으로 이름을 붙였다.
enum Space {
    /// 제목과 부제 사이, 머리 · 꼬리 줄의 좌우 맞춤, 작은 뱃지의 위아래 여백.
    static let hairline: CGFloat = 2
    /// 라벨과 칸 사이, 촘촘한 목록 줄 사이.
    static let tight: CGFloat = 4
    /// 카드 안 줄 사이, 한 줄 안 요소 사이.
    static let row: CGFloat = 6
    /// 한 줄에 나란한 칸 묶음 사이, 뱃지의 좌우 여백.
    static let group: CGFloat = 8
    /// 카드와 카드 사이, 카드 안 묶음과 묶음 사이.
    static let section: CGFloat = 10
    /// 카드 안쪽 여백.
    static let card: CGFloat = 12
    /// 화면 바깥 여백.
    static let screen: CGFloat = 14
}

/// 모서리 반지름.
enum Radius {
    static let card: CGFloat = 12
    static let appIcon: CGFloat = 9
    static let keyCap: CGFloat = 6
    /// 아이콘 버튼의 호버 배경.
    static let iconButton: CGFloat = 5
    /// 여러 줄 입력칸(메모)의 테두리.
    static let field: CGFloat = 5
}

/// 여러 줄이 맞춰야 하는 열의 폭.
enum Column {
    /// 왼쪽 라벨 열. 칸 이름 열 글자 안팎이 들어간다. 칸 이름을 고치는 칸도 같은 폭으로 둬 줄의 시작을 맞춘다.
    static let label: CGFloat = 90
    /// 목록 줄의 삭제 · 복구 버튼 자리. 「삭제」와 「복구」가 같은 자리 · 같은 폭이라 두 번째 클릭이 「복구」에 닿는다 (#1485).
    static let slotButton: CGFloat = 52
    /// 편집 화면 필드 줄의 용도 선택.
    static let purpose: CGFloat = 86
    /// 참조 추가 열 보기의 열 하나 폭 (#1507). 항목 이름 · 필드 줄(이름 · 용도)이 한 줄에 들어간다.
    static let reference: CGFloat = 280
    /// 참조 추가 열 보기의 열 높이. 필드 열을 펼쳐도 윈도우 높이는 그대로이고 열 안이 스크롤된다.
    static let referenceHeight: CGFloat = 440
}

/// 화면에 머무는 시간(초).
enum Duration {
    /// 토스트 (#1512). 「항목 › 필드」 한 줄을 읽을 만큼이다.
    static let toast: TimeInterval = 4
}

/// 흐리게 보이는 정도.
enum Emphasis {
    /// 삭제 예정 항목 줄 (#1485).
    static let pending: Double = 0.5
}

/// 색. 시스템 색을 쓰임 이름으로 부른다.
enum Palette {
    static let muted = Color.secondary
    static let warning = Color.orange
    static let ok = Color.green
    static let onAccent = Color.white
    static let accent = Color.accentColor
    static let accentFaded = Color.accentColor.opacity(0.6)
    static let cardBorder = Color.primary.opacity(0.08)
    static let cardBorderWidth: CGFloat = 1
    /// 마우스를 올린 아이콘 버튼의 배경. 어느 줄의 어느 버튼을 누를지 보이게 한다.
    static let hoverFill = Color.primary.opacity(0.1)
    /// 열 보기에서 고른 줄 · 놓을 필드의 배경 (#1507). 어느 항목 · 필드에 값을 놓는지 보이게 한다.
    static let selectedFill = Color.accentColor.opacity(0.18)
    /// 토스트의 배경 (#1512). 내용 위에 겹쳐 뜨므로 뒤 글자가 비치지 않게 불투명하다.
    static let toastFill = Color(nsColor: .windowBackgroundColor)
}

/// 글꼴과 글자 색을 묶은 글자 모양. `.textStyle(.note)` 로 쓴다.
enum TextStyle {
    /// 카드 제목.
    case sectionTitle
    /// 카드 안 묶음 제목.
    case subsectionTitle
    /// 앱 이름.
    case appTitle
    /// 앱 아이콘의 기호.
    case appIcon
    /// 본문.
    case body
    /// 목록 줄의 이름 · 결과 한 줄.
    case emphasis
    /// 값 · 상태 글자 (색 없음).
    case caption
    /// 설명 · 상태 문구.
    case note
    /// 가장 작은 설명.
    case fine
    /// 주의 문구.
    case warning
    /// 완료 문구.
    case success
    /// 줄 옆의 작은 표시 (보류 등).
    case badge
    /// 단축키 표시.
    case keyCap
    /// 고정폭 작은 글자 (환경 변수 · 명령).
    case codeSmall
    /// 고정폭 본문 (복구 코드 입력).
    case code
    /// 고정폭 큰 글자 (복구 코드 표시).
    case codeLarge

    var font: Font {
        switch self {
        case .sectionTitle: return .subheadline.weight(.semibold)
        case .subsectionTitle: return .caption.weight(.semibold)
        case .appTitle: return .headline
        case .appIcon: return .system(size: 17, weight: .semibold)
        case .body: return .body
        case .emphasis: return .callout
        case .caption, .note, .warning, .success: return .caption
        case .fine: return .caption2
        case .badge: return .caption2.weight(.semibold)
        case .keyCap: return .system(.body, design: .rounded).weight(.semibold)
        case .codeSmall: return .system(.caption, design: .monospaced)
        case .code: return .system(.body, design: .monospaced)
        case .codeLarge: return .system(.title3, design: .monospaced).weight(.semibold)
        }
    }

    /// nil 이면 둘러싼 뷰의 글자 색을 그대로 쓴다.
    var color: Color? {
        switch self {
        case .note, .fine: return Palette.muted
        case .warning, .badge: return Palette.warning
        case .success: return Palette.ok
        case .appIcon: return Palette.onAccent
        default: return nil
        }
    }
}

extension View {
    /// 색이 없는 글자 모양은 글자 색을 걸지 않는다. 둘러싼 뷰(비활성 버튼 등)의 색을 덮지 않기 위해서다.
    @ViewBuilder
    func textStyle(_ style: TextStyle) -> some View {
        if let color = style.color {
            font(style.font).foregroundColor(color)
        } else {
            font(style.font)
        }
    }
}

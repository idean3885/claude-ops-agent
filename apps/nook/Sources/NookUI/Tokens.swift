import NookDesign
import SwiftUI

/// 화면 디자인 토큰 (#1474). 화면 코드는 여백 · 간격 · 모서리 · 글꼴 · 색을 여기 이름으로만 쓴다.
/// 숫자를 화면 코드에 직접 쓰면 selftest-nook.sh 가 실패한다. 값을 바꾸면 모든 화면이 함께 바뀐다.

/// 여백과 간격. 작은 것부터 쓰임으로 이름을 붙였다.
public enum Space {
    /// 이어 붙은 면(스크롤 마스크). 사이에 틈이 있으면 그 줄의 내용이 보이지 않는다.
    public static let none: CGFloat = 0
    /// 제목과 부제 사이, 머리 · 꼬리 줄의 좌우 맞춤, 작은 뱃지의 위아래 여백.
    public static let hairline: CGFloat = 2
    /// 라벨과 칸 사이, 촘촘한 목록 줄 사이.
    public static let tight: CGFloat = 4
    /// 카드 안 줄 사이, 한 줄 안 요소 사이.
    public static let row: CGFloat = 6
    /// 한 줄에 나란한 칸 묶음 사이, 뱃지의 좌우 여백.
    public static let group: CGFloat = 8
    /// 카드와 카드 사이, 카드 안 묶음과 묶음 사이.
    public static let section: CGFloat = 10
    /// 카드 안쪽 여백.
    public static let card: CGFloat = 12
    /// 화면 바깥 여백.
    public static let screen: CGFloat = 14
}

/// 모서리 반지름.
public enum Radius {
    /// 카드 · 토스트. 값은 Nook Capture 의 도구 막대와 같이 쓴다(SurfaceStyle).
    public static let card = SurfaceStyle.cornerRadius
    public static let keyCap: CGFloat = 6
    /// 테두리 없는 버튼의 호버 배경. 값은 Nook Capture 와 같이 쓴다.
    public static let iconButton = HoverStyle.cornerRadius
    /// 여러 줄 입력칸(메모)의 테두리.
    public static let field: CGFloat = 5
}

/// 글자 버튼과 글자 메뉴의 크기 (#1571). 역할과 따로 정한다. 나란히 놓인 버튼끼리는 같은 크기를 쓴다.
public enum ButtonSize {
    public static let standard = ControlSize.small
}

/// 여러 줄이 맞춰야 하는 열의 폭.
public enum Column {
    /// 왼쪽 라벨 열. 칸 이름 열 글자 안팎이 들어간다. 칸 이름을 고치는 칸도 같은 폭으로 둬 줄의 시작을 맞춘다.
    public static let label: CGFloat = 90
    /// 특수문자 한 글자 · 순서 번호의 칸.
    public static let symbol: CGFloat = 22
    /// 목록에서 이름을 고치는 입력란의 최소 폭 (#1571).
    public static let rename: CGFloat = 240
    /// 편집 화면 필드 줄의 용도 선택.
    public static let purpose: CGFloat = 86
    /// 상단 바 팝오버의 폭 (#1552). 셸과 Secrets 팝오버가 같은 폭이라 탭을 바꿔도 같은 자리 · 같은 폭이다.
    /// 앱 설명이 한 줄로 짧아, 이름 · 설명 오른쪽이 비지 않을 만큼만 둔다(이전 420).
    public static let panel: CGFloat = 360
    /// 설정 슬라이더 폭 (#1552). 옆에 「기본값으로」가 같은 줄에 들어갈 만큼만 둔다.
    public static let slider: CGFloat = 220
    /// 참조 추가 열 보기의 열 하나 폭 (#1507). 윈도우를 조절하기 전의 폭이다. 항목 이름 · 필드 줄(이름 · 용도)이 한 줄에 들어간다.
    public static let reference: CGFloat = 280
    /// 참조 추가 열 보기의 내용 높이. 필드 열을 펼쳐도 윈도우 높이는 그대로이고 열 안이 스크롤된다.
    public static let referenceHeight: CGFloat = 510
}

/// 앱 아이콘 크기 (#1552). 앱 이름 옆에는 기호가 아니라 그 앱의 아이콘을 둔다.
public enum AppIconSize {
    /// 앱 화면(팝오버 · 모듈 탭)의 제목 줄.
    public static let page: CGFloat = 44
    /// 홈의 앱 목록 줄.
    public static let row: CGFloat = 32
}

/// 메뉴 막대의 항목 표시 (#1562). 항목이 하나면 한 줄로 크게, 둘이면 두 줄로 작게 보인다. 어느 쪽이든 줄마다 자기 아이콘이 있다.
public enum MenuBarLook {
    /// Nook 아이콘의 한 변.
    public static let mark: CGFloat = 18
    /// 상태 항목 그림의 높이. 메뉴 막대(22pt 이상) 안에 들어간다.
    public static let height: CGFloat = 20
    /// Nook 아이콘과 항목 사이.
    public static let gap: CGFloat = 5

    public struct Row {
        public let icon: CGFloat
        public let font: NSFont
        /// 아이콘과 값 사이.
        public let gap: CGFloat
    }

    public static let single = Row(icon: 14, font: .monospacedDigitSystemFont(ofSize: 12, weight: .medium), gap: 4)
    public static let stacked = Row(icon: 9, font: .monospacedDigitSystemFont(ofSize: 9, weight: .medium), gap: 3)

    public static func row(count: Int) -> Row { count > 1 ? stacked : single }
}

/// 화면에 머무는 시간(초).
public enum Duration {
    /// 토스트 (#1512). 「항목 › 필드」 한 줄을 읽을 만큼이다.
    public static let toast: TimeInterval = 4
    /// 줄어든 글자에 마우스를 올린 뒤 전체를 보이기까지 (#1571). 목록을 훑고 지나갈 때는 뜨지 않을 만큼이다.
    public static let tip: TimeInterval = 0.3
    /// 클릭해서 복사한 자리에 「복사 완료!」가 머무는 시간 (#1571).
    public static let copied: TimeInterval = 1.5
    /// 틀린 입력을 알리는 흔들림.
    public static let shake: TimeInterval = 0.4
}

/// 상태 신호등 (#1552). 상태는 이름 옆의 점 하나로 보이고, 같은 상태를 글자로 다시 적지 않는다.
/// 화면은 상태를 이 셋 중 하나로 옮겨 StatusDot 으로 그린다.
public enum StatusLight: Equatable {
    /// 켜짐 · 열림 · 정상.
    case on
    /// 꺼짐 · 잠김 · 대기.
    case off
    /// 사람이 조치해야 함(없음 · 복구 필요 · 읽지 못함 · 권한 필요).
    case alert

    public var color: Color {
        switch self {
        case .on: return .green
        case .off: return .gray
        case .alert: return .red
        }
    }

    /// 점 지름.
    public static let size: CGFloat = 8
}

/// 토글 아이콘의 색 (#1552). 버튼(ButtonKind · IconButton)과 따로 정한다. 켜짐은 글자색(밝은 화면에서 검정), 꺼짐은 회색이다.
/// 강조색(파랑)은 쓰지 않는다.
public enum ToggleLook {
    public static let on = Color.primary
    public static let off = Color.secondary
}

/// 클릭 유도 (#1562). 눌러 주기를 바라는 버튼을 마우스를 올리기 전에도 눈에 띄게 한다. 호버 음영(Palette.hoverFill)과 따로다.
/// 지금은 강조색(파랑) 하나다. 깜빡임 같은 효과를 더할 때도 여기와 CallToActionLook 만 고친다.
public enum CallToAction {
    public static let color = Color.accentColor
}


/// 색. 시스템 색을 쓰임 이름으로 부른다.
public enum Palette {
    public static let muted = Color.secondary
    public static let warning = Color.orange
    /// 복구할 수 없는 동작(항목 삭제)의 아이콘 (#1576).
    public static let danger = Color.red
    public static let ok = Color.green
    /// 유리 바탕의 톤 (#1571). 값은 ToneStyle 하나다.
    public static func tone(_ scheme: ColorScheme) -> [Color] {
        (scheme == .dark ? ToneStyle.dark : ToneStyle.light).map(Color.init(rgb:))
    }
    /// 카드 유리: 톤 위에 얹는 흰빛 · 위쪽 가장자리의 빛 · 아래 그림자 (#1571).
    public static func cardGlass(_ scheme: ColorScheme) -> Color { .white.opacity(scheme == .dark ? 0.06 : 0.5) }
    public static func cardHighlight(_ scheme: ColorScheme) -> Color { .white.opacity(scheme == .dark ? 0.22 : 0.9) }
    public static let cardShadow = Color.black.opacity(0.08)
    public static let cardShadowRadius: CGFloat = 8
    public static let cardShadowOffset: CGFloat = 3
    /// 카드 테두리. 값은 Nook Capture 의 도구 막대와 같이 쓴다(SurfaceStyle).
    public static let cardBorder = Color.primary.opacity(SurfaceStyle.borderOpacity)
    public static let cardBorderWidth = SurfaceStyle.borderWidth
    /// 가로 구분선(SeparatorLine)의 색과 가운데 두께 (#1552). 카드 테두리보다 조금 진해 카드 안 묶음 경계가 보인다.
    public static let separator = Color.primary.opacity(0.16)
    public static let separatorThickness: CGFloat = 1.5
    /// 가로 구분선 양 끝의 얇아지는 구간 길이. 그 사이는 같은 굵기이고, 선 길이는 카드 안쪽 폭을 따른다.
    /// 큰 화면을 지원하게 되면 이 값을 폭에 대한 비율로 바꾼다.
    public static let separatorTaper: CGFloat = 24
    /// 마우스를 올린 테두리 없는 버튼의 배경. 어느 줄의 어느 버튼을 누를지 보이게 한다. 값은 Nook Capture 와 같이 쓴다.
    public static let hoverFill = Color.primary.opacity(HoverStyle.opacity)
    /// 켜진 글자 버튼(쓸 특수문자)의 배경 (#1571).
    public static let chipFill = Color.primary.opacity(0.07)
    /// 상위 · 하위 카테고리 제목의 배경 (#1576). 단계가 깊을수록 옅고, 항목 줄에는 배경이 없어 세 단계가 구분된다.
    public static let categoryFill = Color.primary.opacity(0.11)
    public static let subcategoryFill = Color.primary.opacity(0.05)
    /// 열 보기에서 고른 줄 · 놓을 필드의 배경 (#1507). 어느 항목 · 필드에 값을 놓는지 보이게 한다.
    public static let selectedFill = Color.accentColor.opacity(0.18)
    /// 미리보기 바탕 (#1552). 캡처 도구 막대 예시를 흰 화면 위에 놓아, 바꾼 밝기 · 불투명도가 실제 화면에서처럼 보이게 한다.
    public static let previewBackdrop = Color.white
    /// 토스트의 배경 (#1512). 내용 위에 겹쳐 뜨므로 뒤 글자가 비치지 않게 불투명하다.
    public static let toastFill = Color(nsColor: .windowBackgroundColor)
}

extension Color {
    init(rgb: UInt32) {
        self.init(.sRGB, red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }
}

/// 글꼴과 글자 색을 묶은 글자 모양. `.textStyle(.note)` 로 쓴다.
public enum TextStyle {
    /// 카드 제목.
    case sectionTitle
    /// 카드 안 묶음 제목.
    case subsectionTitle
    /// 상위 카테고리 제목 (#1576). 항목 이름(emphasis)보다 크고 진하다.
    case categoryTitle
    /// 하위 카테고리 제목. 항목 이름과 크기가 같고 더 진하다.
    case subcategoryTitle
    /// 앱 이름.
    case appTitle
    /// 앱 아이콘의 기호.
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

    public var font: Font {
        switch self {
        case .sectionTitle: return .subheadline.weight(.semibold)
        case .subsectionTitle: return .caption.weight(.semibold)
        case .categoryTitle: return .title3.weight(.semibold)
        case .subcategoryTitle: return .callout.weight(.semibold)
        case .appTitle: return .headline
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
    public var color: Color? {
        switch self {
        case .note, .fine: return Palette.muted
        case .warning, .badge: return Palette.warning
        case .success: return Palette.ok
        default: return nil
        }
    }
}

public extension View {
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

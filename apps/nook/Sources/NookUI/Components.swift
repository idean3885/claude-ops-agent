import Combine
import NookDesign
import NookModules
import SwiftUI

/// 공용 부품 (#1474). 화면은 여기 부품과 Tokens.swift 의 이름으로 짠다.

/// 카드 제목.
public struct SectionTitle: View {
    let text: String

    public init(_ text: String) { self.text = text }

    public var body: some View {
        Text(text).textStyle(.sectionTitle)
    }
}

/// 라벨이 위에 붙은 칸. 「환경」 「이름」 「종류」처럼 칸 하나에 이름을 단다.
public struct LabeledField<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    public init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            Text(label).textStyle(.note)
            content
        }
    }
}

/// 라벨이 왼쪽에 붙은 칸 줄. 라벨 칸 폭이 같아 여러 줄의 칸 시작이 맞는다.
public struct LabeledRow<Content: View>: View {
    let label: String
    let alignment: VerticalAlignment
    @ViewBuilder let content: Content

    /// 내용이 여러 줄이면 alignment 를 .firstTextBaseline 으로 두어 라벨을 첫 줄에 맞춘다.
    public init(_ label: String, alignment: VerticalAlignment = .center, @ViewBuilder content: () -> Content) {
        self.label = label
        self.alignment = alignment
        self.content = content()
    }

    public var body: some View {
        HStack(alignment: alignment, spacing: Space.row) {
            Text(label)
                .textStyle(.note)
                .frame(width: Column.label, alignment: .trailing)
            content
        }
    }
}

/// 글자 버튼의 역할. 화면의 글자 버튼은 모두 이 셋 중 하나다(selftest 가 확인한다).
/// 역할은 색과 Return 만 정한다. 크기는 모두 ButtonSize 하나라 어떤 역할을 나란히 두어도 높이가 같다 (#1571).
public enum ButtonKind {
    /// 화면의 주 동작. 클릭 유도 색이고 Return 으로 누른다. 화면에 하나만 둔다.
    case primary
    /// 그 밖의 동작.
    case secondary
    /// 때가 됐을 때만 나타나 눌러 주기를 바라는 동작(업데이트, #1562). 클릭 유도 색이고 Return 으로 누르지 않는다.
    case callToAction
}

public extension View {
    /// 모든 글자 버튼은 테두리 있는 모양을 명시하고(자동 모양은 스크롤 영역 안에서 테두리가 빠져 보였다),
    /// 아이콘 버튼과 같이 마우스를 올리면 음영이 진다 (#1552).
    func buttonKind(_ kind: ButtonKind) -> some View {
        buttonLook(kind).controlSize(ButtonSize.standard).modifier(ButtonHover())
    }

    @ViewBuilder
    private func buttonLook(_ kind: ButtonKind) -> some View {
        switch kind {
        case .primary: modifier(CallToActionLook()).keyboardShortcut(.defaultAction)
        case .secondary: buttonStyle(.bordered)
        case .callToAction: modifier(CallToActionLook())
        }
    }

    /// 글자를 누르면 펼쳐지는 메뉴(「더 보기」 · 「연결」)의 모양. 글자 버튼과 나란히 놓여 같은 크기를 쓴다.
    func textMenuLook() -> some View {
        menuStyle(.borderlessButton).controlSize(ButtonSize.standard).fixedSize().hoverHighlight()
    }
}

/// 클릭을 유도하는 버튼의 모양 (#1562). 주 버튼과 업데이트 버튼이 같이 써서 한 번에 바뀐다.
private struct CallToActionLook: ViewModifier {
    func body(content: Content) -> some View {
        content.buttonStyle(.borderedProminent).tint(CallToAction.color)
    }
}

/// 테두리 있는 버튼의 호버 음영 (#1552). 버튼 위에 아이콘 버튼과 같은 색(Palette.hoverFill)을 겹쳐, 마우스가 올라가 있음을 보인다.
/// 누름은 아래 버튼으로 그대로 간다. 누를 수 없는 버튼에는 보이지 않는다.
private struct ButtonHover: ViewModifier {
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .overlay(RoundedRectangle(cornerRadius: Radius.iconButton, style: .continuous)
                .fill(hovering && isEnabled ? Palette.hoverFill : Color.clear)
                .allowsHitTesting(false))
            .onHover { hovering = $0 }
    }
}

/// 아이콘 버튼 (#1474). 마우스를 올리면 둥근 배경이 바로 잡혀 어느 줄의 어느 버튼인지 보인다(애니메이션 없음).
/// 목록 줄 · 칸 줄의 아이콘 동작(수정 · 삭제 · 생성 · 줄 지우기)은 모두 이 부품으로 둔다. 커서는 기본이다.
public struct IconButton: View {
    let icon: ActionIcon
    let help: String
    let danger: Bool
    let action: () -> Void

    /// danger 는 복구할 수 없는 동작이다. 빨간색으로 보인다 (#1576).
    public init(_ icon: ActionIcon, help: String, danger: Bool = false, action: @escaping () -> Void) {
        self.icon = icon
        self.help = help
        self.danger = danger
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: icon.rawValue)
                .foregroundStyle(danger ? AnyShapeStyle(Palette.danger) : AnyShapeStyle(.foreground))
                .padding(Space.tight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight()
        .help(help)
        .accessibilityLabel(help)
    }
}

/// 「더 보기」 메뉴 (#1558). 자주 쓰지 않는 동작을 기본 화면에서 접어 둔다. 안에는 MenuItem 만 둔다.
public struct MoreMenu<Content: View>: View {
    let help: String
    @ViewBuilder let content: Content

    public init(help: String, @ViewBuilder content: () -> Content) {
        self.help = help
        self.content = content()
    }

    public var body: some View {
        Menu("더 보기") { content }
            .textMenuLook()
            .help(help)
    }
}

/// 메뉴 안의 동작 하나 (#1558). macOS 메뉴가 모양과 선택 표시를 그려 버튼 모양(ButtonKind)을 걸지 않는다.
public struct MenuItem: View {
    let title: String
    let action: () -> Void

    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(title, action: action) // 메뉴 항목
    }
}

/// 토글 아이콘 (#1552). 켜고 끄는 상태가 있는 아이콘(헤더 고정 · 값 보기)은 이 부품이고, 한 번 누르는 동작은 IconButton 이다.
/// 켜짐 · 꺼짐은 아이콘 그림과 ToggleLook 색으로 보인다. 버튼 토큰(ButtonKind)과 색 · 모양을 섞지 않는다.
public struct ToggleIcon: View {
    let isOn: Bool
    let on: ActionIcon
    let off: ActionIcon
    let help: String
    let action: () -> Void

    /// on: 켜져 있을 때 보이는 아이콘, off: 꺼져 있을 때 보이는 아이콘. help 는 지금 상태에서 누르면 일어나는 일이다.
    public init(isOn: Bool, on: ActionIcon, off: ActionIcon, help: String, action: @escaping () -> Void) {
        self.isOn = isOn
        self.on = on
        self.off = off
        self.help = help
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: (isOn ? on : off).rawValue)
                .foregroundStyle(isOn ? ToggleLook.on : ToggleLook.off)
                .padding(Space.tight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight()
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// 메뉴 막대에 보일 항목 한 줄 (#1562): 체크 · 항목 아이콘 · 이름 · 지금 값. 줄 전체를 눌러 켜고 끈다.
/// 켜짐 · 꺼짐은 체크 그림과 ToggleLook 색으로 보인다. 항목 아이콘은 메뉴 막대와 같은 그림이다.
public struct MetricToggle: View {
    let metric: Metric
    let value: String?
    let isOn: Bool
    let action: () -> Void

    /// value 는 지금 값이고, 아직 재지 않았으면 nil 이다.
    public init(_ metric: Metric, value: String?, isOn: Bool, action: @escaping () -> Void) {
        self.metric = metric
        self.value = value
        self.isOn = isOn
        self.action = action
    }

    public var body: some View {
        Button(action: action) { line }
            .buttonStyle(.plain)
            .hoverHighlight()
            .help(isOn ? "메뉴 막대에서 \(metric.name) 를 숨깁니다" : "메뉴 막대에 \(metric.name) 를 보입니다")
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var line: some View {
        HStack(spacing: Space.group) {
            Image(systemName: (isOn ? ActionIcon.checked : .unchecked).rawValue)
            Image(nsImage: MonoIcon.make(metric.glyph, name: metric.name))
            Text(metric.name).textStyle(.emphasis)
            Spacer()
            Text(value ?? "-").textStyle(.code)
        }
        .foregroundStyle(isOn ? ToggleLook.on : ToggleLook.off)
        .padding(Space.tight)
        .contentShape(Rectangle())
    }
}

public extension View {
    /// 호버 공통 디자인 (#1488). 마우스를 올린 동안 둥근 배경을 깐다. 테두리 없는 버튼 · 메뉴는 모두 쓴다.
    /// 누를 수 없을 때 보이지 않도록 `.disabled` 보다 먼저 건다.
    func hoverHighlight() -> some View {
        modifier(HoverHighlight())
    }
}

public extension View {
    /// 글자 버튼의 안쪽 여백. 호버 배경이 글자에 달라붙지 않게 한다. 버튼 라벨에 건다.
    func textButtonInset() -> some View {
        padding(.horizontal, Space.tight)
            .contentShape(Rectangle())
    }

    /// 글자 버튼의 호버. 안쪽 여백만큼 바깥을 줄여 글자가 시작하는 자리는 그대로다. 버튼에 건다.
    func textButtonHover() -> some View {
        hoverHighlight()
            .padding(.horizontal, -Space.tight)
    }
}

private struct HoverHighlight: ViewModifier {
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: Radius.iconButton, style: .continuous)
                .fill(hovering && isEnabled ? Palette.hoverFill : Color.clear))
            .onHover { hovering = $0 }
    }
}

/// 토스트 상태 (#1512). 흐름을 막지 않는 알림 한 줄이고 몇 초 뒤 스스로 사라진다. 새 토스트는 이전 것을 바꾼다.
public final class ToastState: ObservableObject {
    @Published public private(set) var text: String?
    private var dismissal: DispatchWorkItem?

    public init() {}

    /// nil 이면 떠 있던 토스트를 지운다.
    public func show(_ text: String?) {
        dismissal?.cancel()
        self.text = text
        guard text != nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.text = nil }
        dismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Duration.toast, execute: work)
    }
}

public extension View {
    /// 화면 위쪽에 토스트를 겹쳐 띄운다. 화면 크기를 바꾸지 않고, 아래 버튼과 클릭을 가리지 않는다.
    func toast(_ state: ToastState) -> some View {
        overlay(alignment: .top) { ToastView(state: state) }
    }
}

private struct ToastView: View {
    @ObservedObject var state: ToastState

    var body: some View {
        if let text = state.text {
            Text(text)
                .textStyle(.emphasis)
                .fixedSize(horizontal: false, vertical: true)
                .padding(Space.card)
                .background(Palette.toastFill, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .strokeBorder(Palette.cardBorder, lineWidth: Palette.cardBorderWidth))
                .padding(Space.screen)
                .allowsHitTesting(false)
        }
    }
}

/// 가로 구분선 (#1552). 카드 안에서 고정된 머리와 그 아래 내용(스크롤 목록 등)처럼, 간격만으로 경계가 안 보이는 두 묶음 사이에 둔다.
/// 선은 카드 안쪽 폭 전체이고, 양 끝 구간(Palette.separatorTaper)만 얇아져 0 이 되므로 끝이 카드 벽에 닿지 않는다. 카드와 카드 사이에는 두지 않는다(카드가 이미 나눈다).
/// 가로선은 이 부품 하나로만 그린다. 화면에서 Divider() 를 쓰면 selftest 가 실패한다.
public struct SeparatorLine: View {
    public init() {}

    public var body: some View {
        TaperedBar()
            .fill(Palette.separator)
            .frame(height: Palette.separatorThickness)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
    }
}

/// 가운데는 같은 굵기이고 양 끝 taper 구간만 0 까지 얇아지는 가로 막대.
private struct TaperedBar: Shape {
    var taper = Palette.separatorTaper

    func path(in rect: CGRect) -> Path {
        let end = min(taper, rect.width / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addQuadCurve(to: CGPoint(x: rect.minX + end, y: rect.minY), control: CGPoint(x: rect.minX + end / 2, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - end, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.midY), control: CGPoint(x: rect.maxX - end / 2, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - end, y: rect.maxY), control: CGPoint(x: rect.maxX - end / 2, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + end, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.midY), control: CGPoint(x: rect.minX + end / 2, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// 상태 신호등 점 (#1552). 색은 StatusLight 토큰이다. 마우스를 올리면 상태 이름이 보여, 색만으로 상태를 알리지 않는다.
public struct StatusDot: View {
    let light: StatusLight
    let name: String

    public init(_ light: StatusLight, name: String) {
        self.light = light
        self.name = name
    }

    public var body: some View {
        Circle()
            .fill(light.color)
            .frame(width: StatusLight.size, height: StatusLight.size)
            .help(name)
            .accessibilityLabel(name)
    }
}

/// 앱 화면의 머리 (#1552). 탭 줄 바로 아래에 앱 아이콘 · 이름 · 설명 한 줄을 같은 자리 · 같은 크기로 둔다.
/// 셸이 그리는 앱 화면(Capture)과 앱이 스스로 그리는 팝오버(Secrets)가 이 부품 하나를 써서, 탭을 바꿔도 머리가 움직이지 않는다.
public struct AppHeader: View {
    let icon: NSImage?
    let symbol: String
    let name: String
    let summary: String

    /// icon 은 앱 번들의 아이콘 파일(AppIconImage)이다. 없으면(개발 빌드) symbol 을 보인다.
    public init(icon: NSImage?, symbol: String, name: String, summary: String) {
        self.icon = icon
        self.symbol = symbol
        self.name = name
        self.summary = summary
    }

    public var body: some View {
        HStack(spacing: Space.section) {
            AppIconView(icon: icon, symbol: symbol, size: AppIconSize.page)
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text(name)
                    .textStyle(.appTitle)
                Text(summary)
                    .textStyle(.note)
            }
            Spacer()
        }
        .padding(.horizontal, Space.hairline)
    }
}

/// 앱 아이콘 그림. 번들의 아이콘 파일을 그대로 그린다.
/// NSApp.applicationIconImage 는 macOS 가 판을 씌워 작게 보여(후보 판), 셸과 앱 화면의 아이콘 크기가 달랐다 (#1552).
public struct AppIconView: View {
    let icon: NSImage?
    let symbol: String
    let size: CGFloat

    public init(icon: NSImage?, symbol: String, size: CGFloat) {
        self.icon = icon
        self.symbol = symbol
        self.size = size
    }

    public var body: some View {
        if let icon {
            Image(nsImage: icon)
                .resizable()
                .frame(width: size, height: size)
        } else {
            Image(systemName: symbol)
                .frame(width: size, height: size)
        }
    }
}

/// 앱 번들의 아이콘 파일(Contents/Resources/AppIcon.icns)을 읽는다. 읽은 것은 기억해 둔다.
public enum AppIconImage {
    private static var cache: [URL: NSImage] = [:]

    /// bundle 은 .app · .nookmodule 번들의 자리다.
    public static func of(bundle: URL?) -> NSImage? {
        guard let url = bundle?.appendingPathComponent("Contents/Resources/AppIcon.icns") else { return nil }
        if let cached = cache[url] { return cached }
        guard let image = NSImage(contentsOf: url) else { return nil }
        cache[url] = image
        return image
    }
}

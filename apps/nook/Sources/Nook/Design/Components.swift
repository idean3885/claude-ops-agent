import Combine
import SwiftUI

/// 공용 부품 (#1474). 화면은 여기 부품과 Tokens.swift 의 이름으로 짠다.

/// 카드 제목.
struct SectionTitle: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).textStyle(.sectionTitle)
    }
}

/// 라벨이 위에 붙은 칸. 「환경」 「이름」 「종류」처럼 칸 하나에 이름을 단다.
struct LabeledField<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            Text(label).textStyle(.note)
            content
        }
    }
}

/// 라벨이 왼쪽에 붙은 칸 줄. 라벨 칸 폭이 같아 여러 줄의 칸 시작이 맞는다.
struct LabeledRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        HStack(spacing: Space.row) {
            Text(label)
                .textStyle(.note)
                .frame(width: Column.label, alignment: .trailing)
            content
        }
    }
}

/// 버튼의 쓰임.
/// - primary: 화면의 주 동작. macOS 기본 버튼(강조 색)이고 Return 으로 누른다. 화면에 하나만 둔다.
/// - secondary: 카드 줄 안의 보조 동작. 작은 크기로 둔다.
enum ButtonKind {
    case primary
    case secondary
}

extension View {
    @ViewBuilder
    func buttonKind(_ kind: ButtonKind) -> some View {
        switch kind {
        case .primary: keyboardShortcut(.defaultAction)
        case .secondary: controlSize(.small)
        }
    }
}

/// 아이콘 버튼 (#1474). 마우스를 올리면 둥근 배경이 바로 잡혀 어느 줄의 어느 버튼인지 보인다(애니메이션 없음).
/// 목록 줄 · 칸 줄의 아이콘 동작(수정 · 삭제 · 생성 · 줄 지우기)은 모두 이 부품으로 둔다. 커서는 기본이다.
struct IconButton: View {
    let systemName: String
    let help: String
    let action: () -> Void

    init(_ systemName: String, help: String, action: @escaping () -> Void) {
        self.systemName = systemName
        self.help = help
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .padding(Space.tight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight()
        .help(help)
    }
}

extension View {
    /// 마우스를 올린 동안 둥근 배경을 깐다. IconButton 과, 버튼이 아닌 아이콘 메뉴(생성 규칙)가 같이 쓴다.
    func hoverHighlight() -> some View {
        modifier(HoverHighlight())
    }
}

private struct HoverHighlight: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: Radius.iconButton, style: .continuous)
                .fill(hovering ? Palette.hoverFill : Color.clear))
            .onHover { hovering = $0 }
    }
}

/// 토스트 상태 (#1512). 흐름을 막지 않는 알림 한 줄이고 몇 초 뒤 스스로 사라진다. 새 토스트는 이전 것을 바꾼다.
final class ToastState: ObservableObject {
    @Published private(set) var text: String?
    private var dismissal: DispatchWorkItem?

    /// nil 이면 떠 있던 토스트를 지운다.
    func show(_ text: String?) {
        dismissal?.cancel()
        self.text = text
        guard text != nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.text = nil }
        dismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Duration.toast, execute: work)
    }
}

extension View {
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

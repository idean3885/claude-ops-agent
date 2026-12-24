import AppKit
import NookUI
import SwiftUI

/// 도구 막대 설정을 캡처하지 않고 연다 (#1552). 셸의 Capture 앱 화면 톱니바퀴가 settings 신호로 부른다.
/// 모든 앱의 설정은 앱 화면에서 열리고, 그 앱의 주 동작(여기서는 영역 드래그)을 거치지 않아도 된다.
/// 화면은 설명 → 설정 카드(밝기 · 불투명도 · 기본값으로) → 가로선 → 흰 바탕의 결과 예시 순서다. 예시는 설정이 적용된 결과만 보이고 누르지 않는다.
final class CaptureSettingsWindow: NSWindowController {
    let model = CaptureSettingsModel()
    private var sizing: WindowSizing?

    init() {
        let preview = CaptureToolbar.preview()
        let width = preview.frame.width + (Space.screen + Space.card) * 2
        let window = GlassWindow(contentRect: .zero, styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = "Capture 설정"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.setGlassContent(CaptureSettingsView(model: model, sizing: { [weak self] in self?.sizing }, previewSize: preview.frame.size))
        // 예시 도구 막대가 잘리지 않는 폭보다는 줄이지 못한다.
        sizing = WindowSizing(window, key: "captureSettingsWindowSize", width: width, minimum: CGSize(width: width, height: 160))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) 를 쓰지 않는다") }

    func present() {
        model.style = ToolbarStyle.load()
        sizing?.prepare()
        NSApp.activate(ignoringOtherApps: true)
        if window?.isVisible != true { window?.center() }
        window?.makeKeyAndOrderFront(nil)
    }
}

/// 도구 막대 설정 값. 바꾸면 바로 저장하고 다음 캡처부터 쓴다.
final class CaptureSettingsModel: ObservableObject {
    @Published var style = ToolbarStyle.load() {
        didSet { if style != oldValue { style.save() } }
    }
}

struct CaptureSettingsView: View {
    @ObservedObject var model: CaptureSettingsModel
    let sizing: () -> WindowSizing?
    let previewSize: CGSize

    var body: some View {
        ResizableContent(sizing) {
            VStack(alignment: .leading, spacing: Space.section) {
                Text("영역을 고르면 아래에 뜨는 도구 막대의 밝기와 불투명도입니다. 바꾼 값은 다음 캡처부터 쓰입니다")
                    .textStyle(.note)
                    .fixedSize(horizontal: false, vertical: true)
                GlassCard {
                    HStack(spacing: Space.group) {
                        Grid(alignment: .leading, horizontalSpacing: Space.group, verticalSpacing: Space.row) {
                            slider("밝기", value: $model.style.brightness, in: ToolbarStyle.brightnessRange)
                            slider("불투명도", value: $model.style.opacity, in: ToolbarStyle.opacityRange)
                        }
                        Spacer()
                        Button("기본값으로") { model.style = .standard }
                            .buttonKind(.secondary)
                            .disabled(model.style == .standard)
                    }
                }
                // 위는 설정, 아래는 그 설정이 적용된 결과다.
                SeparatorLine()
                ToolbarPreview(style: model.style)
                    .frame(width: previewSize.width, height: previewSize.height)
                    .padding(Space.card)
                    .frame(maxWidth: .infinity)
                    .background(Palette.previewBackdrop, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                        .strokeBorder(Palette.cardBorder, lineWidth: Palette.cardBorderWidth))
                    .allowsHitTesting(false)
                    .accessibilityLabel("도구 막대 예시")
            }
        }
    }

    private func slider(_ name: String, value: Binding<CGFloat>, in range: ClosedRange<CGFloat>) -> some View {
        GridRow {
            Text(name)
                .textStyle(.body)
                .fixedSize()
            // 토글과 같은 검정 · 회색이다(ToggleLook).
            Slider(value: value, in: range)
                .tint(ToggleLook.on)
                .frame(width: Column.slider)
                .accessibilityLabel(name)
            Text("\(Int((value.wrappedValue * 100).rounded()))%")
                .textStyle(.caption)
                .monospacedDigit()
                .fixedSize()
        }
    }
}

/// 설정이 적용된 도구 막대. 드래그할 때 뜨는 것과 같은 부품이다.
private struct ToolbarPreview: NSViewRepresentable {
    let style: ToolbarStyle

    func makeNSView(context: Context) -> CaptureToolbar { CaptureToolbar.preview() }

    func updateNSView(_ toolbar: CaptureToolbar, context: Context) { toolbar.apply(style) }
}

extension CaptureToolbar {
    /// 예시용 도구 막대: 아무 동작도 하지 않고 사각형 도구 · 빨강이 골라진 모습이다.
    static func preview() -> CaptureToolbar {
        let toolbar = CaptureToolbar(Handlers(pick: { _ in }, toggleFill: {}, pickColor: { _ in }, undo: {}, redo: {}, act: { _ in }, resized: {}))
        toolbar.show(Status(tool: .box, filled: false, color: .red, canUndo: false, canRedo: false))
        return toolbar
    }
}

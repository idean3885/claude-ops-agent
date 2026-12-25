import AppKit
import NookCore
import NookUI
import SwiftUI

final class PasswordGeneratorModel: ObservableObject {
    @Published var session = GeneratorSession(rule: .standard)
    /// 파일로 더한 규칙. 있을 때만 고를 수 있다.
    @Published var presets: [PasswordRule] = []
    /// 프리셋 파일을 읽지 못했거나 규칙 일부를 제외했을 때의 안내.
    @Published var notice: String?
    @Published var revealed = false
    /// 방금 복사했다. 암호 자리에 「복사 완료!」를 잠깐 보인다.
    @Published var justCopied = false
}

/// 암호 생성기 (#1571). 수정 화면의 「생성」이 연다. 브라우저에서 암호를 바꾸는 동안에도 위에 떠 있고, 만든 암호를 닫을 때까지 기억한다.
/// 사이트에서 바꾼 뒤 「확인」을 누르면(복사했으면 Esc 로 닫을 때도) 수정 화면에 입력할지 묻는다.
final class PasswordGeneratorPanel: NSObject {
    private let model = PasswordGeneratorModel()
    private let window: GlassPanel
    private var dismissal: DispatchWorkItem?
    private var sizing: WindowSizing?
    private var enter: ((GeneratorSession.Made) -> Void)?

    override init() {
        window = GlassPanel(contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        window.title = "암호 생성기"
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.onClose = { [weak self] in self?.closeOrAsk() }
        window.setGlassContent(PasswordGeneratorView(model: model, sizing: { [weak self] in self?.sizing }, copy: { [weak self] in self?.copy() }, confirm: { [weak self] in self?.ask() }))
        sizing = WindowSizing(window, key: "generatorWindowSize", width: 340, minimum: CGSize(width: 320, height: 240))
    }

    /// 복사했지만 아직 입력하지 않은 암호가 있다. 수정 화면은 이것을 먼저 정한 뒤 저장하거나 닫는다.
    var hasUnusedCopy: Bool { window.isVisible && model.session.asksBeforeClosing }

    /// beside 옆에 연다. enter 는 사람이 입력을 승인했을 때 암호와 그 규칙을 받는다.
    func present(rule: PasswordRule, presets: PasswordRules.Loaded, beside parent: NSWindow?, enter: @escaping (GeneratorSession.Made) -> Void) {
        if hasUnusedCopy { return ask() }
        self.enter = enter
        model.session = GeneratorSession(rule: rule)
        model.presets = presets.rules
        model.notice = presets.notice
        model.revealed = false
        model.justCopied = false
        sizing?.prepare()
        if let parent, let visible = (parent.screen ?? NSScreen.main)?.visibleFrame {
            let right = parent.frame.maxX + Space.section
            let x = right + window.frame.width <= visible.maxX ? right : max(visible.minX, parent.frame.minX - window.frame.width - Space.section)
            window.setFrameTopLeftPoint(NSPoint(x: x, y: parent.frame.maxY))
        }
        window.makeKeyAndOrderFront(nil)
    }

    /// 수정 화면이 닫혔다. 넣을 자리가 없어 묻지 않고 닫는다.
    func dismiss() {
        window.orderOut(nil)
        forget()
    }

    /// 입력할지 묻는다. 「입력」은 수정 화면에 넣고 닫고, 「입력 안 함」은 넣지 않고 닫는다. 「취소」만 생성기로 돌아간다.
    /// 수정 화면을 닫을 때의 「저장 · 저장 안 함 · 취소」와 같은 순서다.
    func ask() {
        window.makeKeyAndOrderFront(nil)
        guard window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "이 암호를 입력하시겠습니까?"
        alert.informativeText = (model.session.copied == nil ? "만든 암호를" : "마지막으로 복사한 암호를") + " 수정 화면의 값에 넣습니다. 저장해야 금고에 반영됩니다."
        alert.addButton(withTitle: "입력")
        alert.addButton(withTitle: "입력 안 함")
        alert.addButton(withTitle: "취소")
        alert.beginSheetModal(for: window) { [weak self] response in
            // 시트가 닫히는 중에 생성기를 내리면 시트만 닫히고 생성기가 남는다. 다 닫힌 다음 차례에 내린다.
            DispatchQueue.main.async { self?.answer(response) }
        }
    }

    private func answer(_ response: NSApplication.ModalResponse) {
        switch response {
        case .alertFirstButtonReturn:
            let made = model.session.entry, enter = enter
            dismiss()
            enter?(made)
        case .alertSecondButtonReturn: dismiss()
        default: break
        }
    }

    private func closeOrAsk() {
        if model.session.asksBeforeClosing { ask() } else { dismiss() }
    }

    private func copy() {
        SecretClipboard.copyGenerated(model.session)
        model.session.markCopied()
        model.justCopied = true
        dismissal?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.model.justCopied = false }
        dismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Duration.copied, execute: work)
    }

    /// 닫은 뒤 암호를 메모리에 남기지 않는다.
    private func forget() {
        enter = nil
        model.session = GeneratorSession(rule: .standard)
    }
}

/// 닫기 버튼과 Esc 를 모두 onClose 로 보낸다.
private final class GlassPanel: NSPanel {
    var onClose: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func performClose(_ sender: Any?) { onClose?() }
    override func close() { onClose?() }
    override func cancelOperation(_ sender: Any?) { onClose?() }
}

struct PasswordGeneratorView: View {
    @ObservedObject var model: PasswordGeneratorModel
    let sizing: () -> WindowSizing?
    let copy: () -> Void
    let confirm: () -> Void
    /// 가장 긴 암호(두 줄)의 높이. 길이를 바꿔도 아래 카드가 움직이지 않는다.
    private static let passwordHeight: CGFloat = 34

    private var rule: PasswordRule { model.session.rule }

    var body: some View {
        ResizableContent(sizing) {
            VStack(alignment: .leading, spacing: Space.section) {
                GlassCard {
                    HStack(spacing: Space.row) {
                        Button(action: copy) { password }
                            .buttonStyle(.plain)
                            .hoverHighlight()
                            .help("클릭하면 복사합니다. 클립보드에서는 60초 뒤 지웁니다")
                            .accessibilityLabel("만든 암호 복사")
                        ToggleIcon(isOn: model.revealed, on: .hide, off: .reveal, help: model.revealed ? "가리기" : "보기") { model.revealed.toggle() }
                        IconButton(.refresh, help: "같은 조건으로 다시 생성") { model.session.regenerate() }
                    }
                }
                GlassCard {
                    if model.presets.count > 1 { presetPicker }
                    if let notice = model.notice { Text(notice).textStyle(.warning) }
                    HStack(spacing: Space.group) {
                        Text("길이").textStyle(.note)
                        Slider(value: Binding(get: { Double(rule.length) }, set: { use(rule.with(length: Int($0.rounded()))) }),
                               in: Double(PasswordRule.lengthRange.lowerBound)...Double(PasswordRule.lengthRange.upperBound))
                            .tint(ToggleLook.on)
                            .accessibilityLabel("길이")
                        Stepper("\(rule.length)", value: Binding(get: { rule.length }, set: { use(rule.with(length: $0)) }), in: PasswordRule.lengthRange)
                            .monospacedDigit()
                            .fixedSize()
                    }
                    Grid(alignment: .leading, horizontalSpacing: Space.card, verticalSpacing: Space.row) {
                        GridRow {
                            minimum("대문자", rule.minimumUppercase) { rule.with(uppercase: $0) }
                            minimum("소문자", rule.minimumLowercase) { rule.with(lowercase: $0) }
                        }
                        GridRow {
                            minimum("숫자", rule.minimumDigits) { rule.with(digits: $0) }
                            minimum("특수문자", rule.minimumSymbols) { rule.with(minimumSymbols: $0) }
                                .disabled(rule.symbols.isEmpty)
                        }
                    }
                    SeparatorLine()
                    Text("쓸 특수문자. 사이트가 거부하는 것을 눌러 제외하세요").textStyle(.fine)
                    WrapLayout {
                        ForEach(PasswordRule.selectableSymbols, id: \.self) { symbol in symbolButton(symbol) }
                    }
                }
            }
        } footer: {
            HStack {
                Text("사이트에서 바꾼 뒤 누르세요").textStyle(.fine)
                Spacer()
                Button("확인", action: confirm).buttonKind(.primary)
            }
        }
    }

    /// 클릭하면 복사되는 암호. 처음에는 가려 둔다.
    private var password: some View {
        let text = model.session.current.password
        return Text(model.justCopied ? "복사 완료!" : model.revealed ? text : String(repeating: "•", count: text.count))
            .textStyle(model.justCopied ? .success : .code)
            .lineLimit(2)
            .frame(maxWidth: .infinity, minHeight: Self.passwordHeight, alignment: .leading)
            .padding(Space.tight)
            .contentShape(Rectangle())
    }

    private var presetPicker: some View {
        Picker("시작 규칙", selection: Binding(get: { rule.name }, set: { name in
            if let preset = model.presets.first(where: { $0.name == name }) { use(preset) }
        })) {
            ForEach(model.presets, id: \.name) { Text($0.name).tag($0.name) }
        }
    }

    private func minimum(_ name: String, _ count: Int, change: @escaping (Int) -> PasswordRule) -> some View {
        Stepper("\(name) \(count)개 이상", value: Binding(get: { count }, set: { use(change($0)) }), in: 0...9)
            .textStyle(.caption)
            .monospacedDigit()
    }

    private func symbolButton(_ symbol: Character) -> some View {
        let isOn = rule.symbols.contains(symbol)
        return Button { use(rule.toggling(symbol)) } label: {
            Text(String(symbol))
                .textStyle(.code)
                .foregroundStyle(isOn ? ToggleLook.on : ToggleLook.off)
                .frame(width: Column.symbol, height: Column.symbol)
                .background(RoundedRectangle(cornerRadius: Radius.iconButton, style: .continuous).fill(isOn ? Palette.chipFill : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight()
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func use(_ rule: PasswordRule) { model.session.use(rule) }
}

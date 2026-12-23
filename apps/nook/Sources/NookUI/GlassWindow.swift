import AppKit

/// Nook 의 제목 있는 윈도우 · 시트 (#1571). 모두 Esc 로 닫힌다. 닫기 버튼과 같은 길이라, 저장하지 않은 입력이 있으면 windowShouldClose 가 묻는다.
open class GlassWindow: NSWindow {
    /// Esc 를 먼저 받을 자리. true 를 돌려주면 윈도우를 닫지 않는다(목록에서 이름을 고치는 중이면 고치기만 취소한다).
    public var onEscape: (() -> Bool)?
    /// 입력 중에 입력란 밖을 눌렀을 때. 있으면 그 전에 초점도 놓는다.
    /// macOS 는 초점을 받지 않는 자리(빈 곳 · 글자 · 그림)를 눌러도 입력란의 초점을 그대로 둔다.
    public var onClickOutsideField: (() -> Void)?

    /// 입력란이 초점을 갖고 있어도 Esc 가 닿도록 윈도우가 이벤트를 나누기 전에 본다.
    /// 한글을 조합하는 중이거나 시트가 떠 있으면 그쪽이 받는다.
    override open func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { leaveField(for: event) }
        guard event.type == .keyDown, event.keyCode == 53, attachedSheet == nil,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              (firstResponder as? NSTextView)?.hasMarkedText() != true else { return super.sendEvent(event) }
        escape()
    }

    private func leaveField(for event: NSEvent) {
        guard let onClickOutsideField, let editor = firstResponder as? NSTextView, editor.isFieldEditor else { return }
        // 입력란(NSTextField)의 테두리 · 여백을 누른 것도 입력란 안이다.
        let field = (editor.delegate as? NSView) ?? editor
        guard !field.bounds.contains(field.convert(event.locationInWindow, from: nil)) else { return }
        makeFirstResponder(nil)
        onClickOutsideField()
    }

    public func escape() {
        if onEscape?() == true { return }
        performClose(nil)
    }
}

public extension NSAlert {
    /// 저장하지 않은 입력이 있는 윈도우를 닫기 전에 묻는다.
    static func confirmDiscard(on window: NSWindow, title: String = "저장하지 않은 내용이 있습니다.", detail: String, save: @escaping () -> Void, discard: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "저장")
        alert.addButton(withTitle: "저장 안 함")
        alert.addButton(withTitle: "취소")
        alert.beginSheetModal(for: window) { response in
            switch response {
            case .alertFirstButtonReturn: save()
            case .alertSecondButtonReturn: discard()
            default: break
            }
        }
    }
}

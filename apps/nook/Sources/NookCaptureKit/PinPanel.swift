import AppKit

/// 화면 위에 고정한 캡처. 끌어서 옮기고, 두 번 누르거나 Esc 로 닫는다. 오른쪽 클릭 메뉴에 복사 · 저장 · 닫기가 있다.
final class PinPanel: NSPanel {
    private let output: CaptureOutput
    private let onClosed: (PinPanel) -> Void

    init(output: CaptureOutput, frame: NSRect, onClosed: @escaping (PinPanel) -> Void) {
        self.output = output
        self.onClosed = onClosed
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .floating
        hidesOnDeactivate = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = PinView(frame: NSRect(origin: .zero, size: frame.size))
        view.image = NSImage(cgImage: output.image, size: output.size)
        view.imageScaling = .scaleAxesIndependently
        view.setAccessibilityLabel("고정한 화면 캡처")
        let menu = NSMenu()
        for (title, action) in [("복사", #selector(copyImage)), ("저장", #selector(saveImage)), ("닫기", #selector(closePin))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        view.menu = menu
        contentView = view
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { closePin() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { closePin() } else { super.keyDown(with: event) }
    }

    @objc private func copyImage() { output.copy() }
    @objc private func saveImage() { _ = output.save() }
    @objc func closePin() {
        orderOut(nil)
        onClosed(self)
    }
}

private final class PinView: NSImageView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { (window as? PinPanel)?.closePin() } else { window?.performDrag(with: event) }
    }
}

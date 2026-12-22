import AppKit

/// 화면 하나를 덮는 선택 · 마크업 화면. 멈춘 화면 이미지는 아래 레이어가 보이고, 여기서는 딤드 · 테두리 · 표시만 얹는다.
public final class CaptureView: NSView, NSTextFieldDelegate {
    public enum Action { case copy, save, pin, cancel }

    /// 마우스를 누른 동안 하는 일 하나.
    private enum Drag {
        /// 영역을 새로 고른다.
        case select(from: CGPoint)
        /// 영역의 꼭짓점이나 변을 끈다. 맞은편은 그대로다.
        case resizeSelection(CaptureGeometry.ResizeGrip)
        /// 영역을 크기 그대로 옮긴다.
        case moveSelection(from: CGPoint, rect: CGRect)
        case draw(from: CGPoint)
        /// 그려 둔 사각형의 꼭짓점 · 변을 끌거나 사각형을 옮긴다. before 는 실행 취소로 돌아갈 상태다.
        case resizeBox(Int, CaptureGeometry.ResizeGrip, before: [Markup])
        case moveBox(Int, from: CGPoint, rect: CGRect, before: [Markup])
    }

    private static let dimAlpha: CGFloat = 0.3
    static let hint = "드래그하여 캡처해 주세요"
    /// 아직 고르기 전이면 할 일을 화면 가운데에 보인다. 커서가 십자로 바뀌기 전에는 어둡기만 해서 멈춘 것으로 보인다.
    private(set) var showsHint = true {
        didSet { if oldValue != showsHint { refresh() } }
    }

    public private(set) var selection: CGRect?
    public private(set) var markups: [Markup] = []
    public var tool: MarkupTool? {
        didSet {
            commitText()
            if tool != .box { selectedBox = nil }
            updateToolbar()
            refresh()
        }
    }
    public var onAction: ((Action) -> Void)?
    /// 이 화면에서 새로 고르기 시작했다. 다른 화면의 선택을 지운다.
    var onSelectionStart: (() -> Void)?

    /// 채움 · 색 · 크기 · 자리를 바꿀 사각형. 방금 그렸거나 누른 것이다.
    public private(set) var selectedBox: Int?
    /// 다음에 그릴 표시의 채움과 색. 마지막에 고른 상태를 이어 간다.
    private var fillsBoxes = false
    private var color = MarkupColor.red
    /// 바꾸기 전의 표시들. 그리기 · 채움 · 색 · 크기 · 자리를 모두 하나씩 취소한다.
    private var history: [[Markup]] = []
    /// 취소한 표시들. 다시 실행하면 돌아오고, 새로 그리거나 바꾸면 비운다.
    private var undone: [[Markup]] = []
    private var drag: Drag?
    private var draft: Markup?
    private var textField: NSTextField?
    /// 영역을 처음 고른 뒤에 만든다. 화면마다 미리 만들면 선택 화면이 뜨는 시간이 늘어난다.
    private var toolbar: CaptureToolbar?

    /// 영역 밖을 어둡게 하는 네 조각(위 · 아래 · 왼쪽 · 오른쪽). 고르기 전에는 첫 조각이 화면을 다 덮는다.
    private let dims = (0..<4).map { _ in ColorPatch(fill: NSColor(white: 0, alpha: CaptureView.dimAlpha)) }
    private let canvas = MarkupCanvas()
    private let border = ColorPatch(fill: .clear, border: .controlAccentColor)
    /// 고른 사각형의 꼭짓점 손잡이. 어느 사각형을 골랐는지 보이는 표시이기도 하다.
    /// 영역에는 손잡이 점을 두지 않는다: 테두리에 마우스를 가져가면 커서가 바뀌는 것으로 조절할 수 있음을 안다 (#1552).
    private let boxHandles = CaptureView.makeHandles()
    private let hintLabel = HintLabel(CaptureView.hint)

    private static func makeHandles() -> [ColorPatch] {
        (0..<4).map { _ in ColorPatch(fill: .white, border: .controlAccentColor, isRound: true) }
    }

    override public var isFlipped: Bool { true }
    override public var acceptsFirstResponder: Bool { true }
    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override public func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
        // 도구를 쓰는 동안 영역 안쪽은 그리는 자리다.
        if tool == nil, let selection { addCursorRect(selection, cursor: .moveAllDirections) }
        if let selectedRect { addCursorRect(selectedRect.intersection(bounds), cursor: .moveAllDirections) }
        guard #available(macOS 15.0, *) else { return }
        let positions: [NSCursor.FrameResizePosition] = [.topLeft, .topRight, .bottomLeft, .bottomRight]
        for (rect, reach) in [(selection, CaptureGeometry.cornerReach), (selectedRect, CaptureGeometry.boxReach)] {
            guard let rect else { continue }
            // 변은 꼭짓점 자리를 비운 길이만큼 위아래 · 좌우 화살표다 (#1552).
            let inner = rect.insetBy(dx: reach, dy: reach)
            if inner.width > 0 {
                for (y, position) in [(rect.minY, NSCursor.FrameResizePosition.top), (rect.maxY, .bottom)] {
                    addCursorRect(CGRect(x: inner.minX, y: y - reach, width: inner.width, height: reach * 2).intersection(bounds),
                                  cursor: .frameResize(position: position, directions: .all))
                }
            }
            if inner.height > 0 {
                for (x, position) in [(rect.minX, NSCursor.FrameResizePosition.left), (rect.maxX, .right)] {
                    addCursorRect(CGRect(x: x - reach, y: inner.minY, width: reach * 2, height: inner.height).intersection(bounds),
                                  cursor: .frameResize(position: position, directions: .all))
                }
            }
            for (corner, position) in zip(CaptureGeometry.corners(of: rect), positions) {
                addCursorRect(CGRect(x: corner.x - reach, y: corner.y - reach, width: reach * 2, height: reach * 2).intersection(bounds),
                              cursor: .frameResize(position: position, directions: .all))
            }
        }
    }

    func clear() {
        dropText()
        showsHint = false
        selection = nil
        markups = []
        history = []
        undone = []
        tool = nil
        hideToolbar()
        refresh()
    }

    private var selectedRect: CGRect? { selectedBox.flatMap { markups[$0].box } }

    // MARK: 그리기

    override init(frame: NSRect) {
        super.init(frame: frame)
        (dims + [canvas, border] + boxHandles + [hintLabel]).forEach(addSubview)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        refresh()
    }

    /// 지금 상태대로 조각들의 자리를 맞춘다. 화면만 한 것은 여기서도 그리지 않고 자리만 옮긴다.
    private func refresh() {
        for (dim, rect) in zip(dims, CaptureGeometry.outside(of: selection, in: bounds)) { dim.place(rect) }
        canvas.show(markups + [draft].compactMap { $0 }, in: selection)
        border.place(selection?.insetBy(dx: -1, dy: -1))
        // 고른 사각형의 손잡이도 화면에만 보이고 결과 이미지에는 없다.
        place(boxHandles, at: selection == nil ? nil : selectedRect)
        hintLabel.isHidden = !showsHint
        hintLabel.setFrameOrigin(CGPoint(x: (bounds.midX - hintLabel.frame.width / 2).rounded(), y: (bounds.midY - hintLabel.frame.height / 2).rounded()))
    }

    private func place(_ handles: [ColorPatch], at rect: CGRect?) {
        let corners = rect.map(CaptureGeometry.corners)
        for (index, handle) in handles.enumerated() {
            handle.place(corners.map { CGRect(x: $0[index].x - 4, y: $0[index].y - 4, width: 8, height: 8) })
        }
    }


    // MARK: 마우스

    /// 도구 막대가 영역에 붙어 있어 아래 꼭짓점 · 변을 절반 덮는다. 손잡이 자리는 도구 막대보다 먼저 잡는다.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        let target = super.hitTest(point)
        guard let toolbar, let target, target.isDescendant(of: toolbar), let selection else { return target }
        let local = superview.map { convert(point, from: $0) } ?? point
        return CaptureGeometry.resizeGrip(of: selection, at: local, reach: CaptureGeometry.handleReach) == nil ? target : self
    }

    override public func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if textField != nil {
            commitText()
            return
        }
        guard let selection else {
            startSelecting(at: point)
            return
        }
        // 고른 사각형의 손잡이 → 영역의 손잡이 → 사각형 옮기기 → 도구 순으로 본다.
        if let index = selectedBox, let rect = selectedRect,
           let grip = CaptureGeometry.resizeGrip(of: rect, at: point, reach: CaptureGeometry.boxReach) {
            drag = .resizeBox(index, grip, before: markups)
            return
        }
        // 표시를 그린 뒤에도 영역을 넓힐 수 있고, 표시는 화면의 그 자리에 남는다.
        let reach = tool != nil && selection.contains(point) ? CaptureGeometry.handleReach : CaptureGeometry.cornerReach
        if let grip = CaptureGeometry.resizeGrip(of: selection, at: point, reach: reach) {
            drag = .resizeSelection(grip)
            hideToolbar()
            return
        }
        // 도구를 쓰지 않을 때는 아무 사각형이나, 사각형 도구일 때는 고른 사각형만 끌어 옮긴다.
        // 사각형 도구로 다른 사각형 안에서 끌면 새로 그리고, 누르기만 하면 고른다.
        if tool == nil { selectBox(at: point) }
        if let index = selectedBox, let rect = selectedRect, rect.contains(point) {
            drag = .moveBox(index, from: point, rect: rect, before: markups)
            return
        }
        if let tool {
            guard selection.contains(point) else { return }
            if tool == .text { beginText(at: point) } else { drag = .draw(from: point) }
            return
        }
        // 표시는 크기를 바꿀 때처럼 화면의 그 자리에 남는다.
        if selection.contains(point) {
            drag = .moveSelection(from: point, rect: selection)
            return
        }
        // 표시를 그린 뒤에는 다시 고르지 않는다. 잘못 끌어 표시를 잃지 않게 한다.
        if markups.isEmpty { startSelecting(at: point) }
    }

    private func startSelecting(at point: CGPoint) {
        onSelectionStart?()
        showsHint = false
        drag = .select(from: point)
        selection = nil
        hideToolbar()
        refresh()
    }

    override public func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let point = convert(event.locationInWindow, from: nil)
        switch drag {
        case .select(let start): selection = CaptureGeometry.selection(from: start, to: point, in: bounds)
        case .resizeSelection(let grip):
            // 너무 작아지면 직전 크기를 지킨다.
            if let resized = CaptureGeometry.selection(from: grip.anchor, to: grip.end(at: point), in: bounds) { selection = resized }
        case .moveSelection(let start, let rect):
            hideToolbar()
            selection = CaptureGeometry.moved(rect, by: CGSize(width: (point.x - start.x).rounded(), height: (point.y - start.y).rounded()), in: bounds)
        case .draw(let start): extendDraft(from: start, to: point)
        case .resizeBox(let index, let grip, _):
            let rect = CaptureGeometry.rect(from: grip.anchor, to: grip.end(at: point))
            if min(rect.width, rect.height) >= CaptureGeometry.minimumSide { setBox(index, rect) }
        case .moveBox(let index, let start, let rect, _):
            setBox(index, CaptureGeometry.moved(rect, by: CGSize(width: point.x - start.x, height: point.y - start.y), in: bounds))
        }
        refresh()
    }

    private func extendDraft(from start: CGPoint, to point: CGPoint) {
        switch tool {
        case .pen:
            if case .pen(let points) = draft?.shape {
                draft?.shape = .pen(points + [point])
            } else {
                draft = Markup(.pen([start, point]), color: color)
            }
        case .box: draft = Markup(.box(CaptureGeometry.rect(from: start, to: point), filled: fillsBoxes), color: color)
        case .line: draft = Markup(.line(from: start, to: point), color: color)
        case .arrow: draft = Markup(.arrow(from: start, to: point), color: color)
        case .text, nil: break
        }
    }

    private func setBox(_ index: Int, _ rect: CGRect) {
        markups[index].shape = .box(rect, filled: markups[index].isFilled)
    }

    override public func mouseUp(with event: NSEvent) {
        guard let finished = drag else { return }
        drag = nil
        let drawn = draft
        draft = nil
        switch finished {
        case .select, .resizeSelection, .moveSelection: break
        case .resizeBox(_, _, let before), .moveBox(_, _, _, let before):
            // 끄는 동안 여러 번 바뀌어도 실행 취소로는 한 번이다. 누르기만 했으면 남기지 않는다.
            if before != markups { remember(before) }
        case .draw(let start):
            if tool == .box {
                if let drawn, let rect = drawn.box, max(rect.width, rect.height) >= CaptureGeometry.minimumSide {
                    add(drawn)
                    selectedBox = markups.count - 1
                } else {
                    selectBox(at: start)   // 끌지 않고 누르기만 했다.
                }
            } else if let drawn {
                add(drawn)
            }
        }
        // 끌지 않고 누르기만 했으면 다시 알려 준다.
        showsHint = selection == nil
        placeToolbar()
        refresh()
    }

    private func add(_ markup: Markup) {
        remember(markups)
        markups.append(markup)
        updateToolbar()
    }

    /// 표시를 바꾸기 전 상태를 쌓는다. 새로 바꾸면 취소했던 것은 되살리지 않는다.
    private func remember(_ before: [Markup]) {
        history.append(before)
        undone = []
    }

    /// 그 자리의 사각형 중 맨 위를 고른다. 없으면 고른 것을 푼다.
    private func selectBox(at point: CGPoint) {
        selectedBox = markups.lastIndex { $0.box?.insetBy(dx: -4, dy: -4).contains(point) ?? false }
        updateToolbar()
        refresh()
    }

    /// 고른 사각형을 채우거나 비운다. 고른 것이 없으면 다음에 그릴 사각형에 쓴다.
    public func toggleFill() {
        guard drag == nil else { return }
        if let index = selectedBox, let rect = selectedRect {
            remember(markups)
            fillsBoxes = !markups[index].isFilled
            markups[index].shape = .box(rect, filled: fillsBoxes)
        } else if tool == .box {
            fillsBoxes.toggle()
        }
        updateToolbar()
        refresh()
    }

    /// 고른 사각형과 다음에 그릴 표시의 색을 바꾼다. 입력 중인 글자에도 바로 적용한다.
    public func pickColor(_ picked: MarkupColor) {
        color = picked
        textField?.textColor = picked.value
        if let index = selectedBox, markups[index].color != picked {
            remember(markups)
            markups[index].color = picked
        }
        updateToolbar()
        refresh()
    }

    private func placeToolbar() {
        guard let selection else { return }
        let toolbar = self.toolbar ?? makeToolbar()
        toolbar.setFrameOrigin(CaptureGeometry.toolbarOrigin(for: selection, size: toolbar.frame.size, in: bounds))
        toolbar.isHidden = false
        updateToolbar()
    }

    /// 설정 줄은 닫아 둔다. 거의 쓰지 않아 다음에 보일 때 자리를 차지하지 않게 한다.
    private func hideToolbar() {
        toolbar?.setSettings(shown: false)
        toolbar?.isHidden = true
    }

    private func makeToolbar() -> CaptureToolbar {
        let toolbar = CaptureToolbar(CaptureToolbar.Handlers(
            pick: { [weak self] picked in
                guard let self else { return }
                self.tool = self.tool == picked ? nil : picked
            },
            toggleFill: { [weak self] in self?.toggleFill() },
            pickColor: { [weak self] in self?.pickColor($0) },
            undo: { [weak self] in self?.undo() },
            redo: { [weak self] in self?.redo() },
            act: { [weak self] in self?.perform($0) },
            resized: { [weak self] in self?.placeToolbar() }))
        addSubview(toolbar)
        self.toolbar = toolbar
        return toolbar
    }

    private func updateToolbar() {
        let selected = selectedBox.map { markups[$0] }
        toolbar?.show(CaptureToolbar.Status(tool: tool, filled: selected?.isFilled ?? (tool == .box ? fillsBoxes : nil),
                                            color: selected?.color ?? color, canUndo: !history.isEmpty, canRedo: !undone.isEmpty))
        window?.invalidateCursorRects(for: self)
    }

    // MARK: 텍스트

    private func beginText(at point: CGPoint) {
        guard let selection else { return }
        let height = MarkupStyle.font.boundingRectForFont.height + 4
        let field = NSTextField(frame: CGRect(x: point.x, y: point.y, width: max(40, selection.maxX - point.x), height: height))
        field.font = MarkupStyle.font
        field.textColor = color.value
        field.drawsBackground = false
        field.isBordered = false
        field.focusRingType = .none
        field.delegate = self
        addSubview(field)
        textField = field
        window?.makeFirstResponder(field)
    }

    /// Enter 로 끝내거나 다른 곳을 누르면 입력한 글자를 표시로 남긴다.
    public func controlTextDidEndEditing(_ notification: Notification) { commitText() }

    private func commitText() {
        guard let field = textField else { return }
        textField = nil   // 아래에서 초점이 옮겨 가며 다시 불려도 한 번만 남긴다.
        let text = field.stringValue
        let inset = field.cell?.titleRect(forBounds: field.bounds).minX ?? 0
        if !text.isEmpty { add(Markup(.text(text, at: CGPoint(x: field.frame.minX + inset, y: field.frame.minY)), color: color)) }
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        refresh()
    }

    private func dropText() {
        guard let field = textField else { return }
        textField = nil
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
    }

    // MARK: 키

    override public func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: cancelOperation(nil)   // Esc
        case 36, 76: perform(.copy)     // Return · Enter
        case 49: toggleFill()           // Space
        default: super.keyDown(with: event)
        }
    }

    /// Esc: 글자를 입력하는 중이면 그 입력만, 설정 줄이 열려 있으면 그 줄만 닫고, 아니면 캡처를 취소한다.
    override public func cancelOperation(_ sender: Any?) {
        if textField != nil {
            dropText()
        } else if let toolbar, toolbar.showsSettings {
            toolbar.setSettings(shown: false)
        } else {
            perform(.cancel)
        }
    }

    override public func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Caps Lock 은 한영 전환에 쓰므로 켜져 있어도 같게 본다.
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if textField == nil, modifiers == [.command, .shift], event.keyCode == 6 {   // ⇧⌘Z
            redo()
            return true
        }
        guard textField == nil, modifiers == .command else { return super.performKeyEquivalent(with: event) }
        // 한글 입력 상태에서도 같은 키로 동작하게 글자가 아니라 키 자리로 본다.
        switch event.keyCode {
        case 8 where selection != nil: perform(.copy)   // C
        case 1 where selection != nil: perform(.save)   // S
        case 6: undo()                                  // Z
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    private func undo() {
        commitText()
        guard drag == nil, let previous = history.popLast() else { return }
        undone.append(markups)
        restore(previous)
    }

    private func redo() {
        commitText()
        guard drag == nil, let next = undone.popLast() else { return }
        history.append(markups)
        restore(next)
    }

    private func restore(_ state: [Markup]) {
        markups = state
        if let index = selectedBox, index >= markups.count { selectedBox = nil }
        updateToolbar()
        refresh()
    }

    private func perform(_ action: Action) {
        commitText()
        if action != .cancel, selection == nil { return }
        onAction?(action)
    }
}

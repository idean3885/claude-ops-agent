import AppKit
import SwiftUI
import XCTest
@testable import NookUI

/// Esc 로 닫기와 유리 윈도우의 크기 (#1571).
final class GlassWindowTests: XCTestCase {
    private final class Closer: NSObject, NSWindowDelegate {
        var allows = true
        private(set) var asked = 0
        func windowShouldClose(_ sender: NSWindow) -> Bool { asked += 1; return allows }
    }

    private func window() -> GlassWindow {
        let window = GlassWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    private func press(_ window: NSWindow, modifiers: NSEvent.ModifierFlags = []) throws {
        window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                                                        context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53)))
    }

    // 상황: 입력란에 커서가 있는 채 Esc 를 누른다. 기대: 닫기 버튼과 같은 길로 닫힌다. 저장하지 않은 입력이 있으면(닫기를 막으면) 닫히지 않는다.
    func test_입력란에_커서가_있어도_Esc_는_닫기_버튼과_같다() throws {
        let window = window(), closer = Closer(), field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        window.delegate = closer
        window.contentView?.addSubview(field)
        window.orderFrontRegardless()
        XCTAssertTrue(window.makeFirstResponder(field))
        closer.allows = false
        try press(window)
        XCTAssertEqual(closer.asked, 1)
        XCTAssertTrue(window.isVisible)
        closer.allows = true
        try press(window, modifiers: .command)
        XCTAssertTrue(window.isVisible, "⌘Esc 같은 조합은 닫지 않는다")
        try press(window)
        XCTAssertFalse(window.isVisible)
    }

    // 상황: 목록에서 이름을 고치는 중에 Esc 를 두 번 누른다. 기대: 처음은 고치기만 취소하고, 다음에 닫힌다.
    func test_화면이_먼저_쓴_Esc_로는_닫지_않는다() throws {
        let window = window()
        var editing = true
        window.onEscape = { defer { editing = false }; return editing }
        window.orderFrontRegardless()
        try press(window)
        XCTAssertTrue(window.isVisible)
        try press(window)
        XCTAssertFalse(window.isVisible)
    }

    // 상황: 내용이 정해진 크기인 화면을 유리 윈도우에 넣는다. 기대: 제목 막대가 내용을 가리지 않게 그만큼 크고, glassChrome 이 그 차이다.
    func test_제목_막대만큼_더해도_내용이_가려지지_않는다() {
        let window = window()
        let host = window.setGlassContent(Color.red.frame(width: 300, height: 120))
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.contentLayoutRect.size, CGSize(width: 300, height: 120))
        XCTAssertEqual(window.frame.height - window.glassChrome.height, 120)
        XCTAssertGreaterThan(window.glassChrome.height, 0)
    }

    // 상황: 목록에서 이름을 고치다가 입력란 안과 빈 곳을 차례로 누른다. 기대: 안을 누르면 이어서 고치고, 빈 곳을 누르면 초점을 놓고 알린다.
    func test_입력란_밖을_누르면_고치기를_끝낸다() throws {
        let window = window(), field = NSTextField(frame: NSRect(x: 10, y: 10, width: 80, height: 22))
        var left = 0
        window.onClickOutsideField = { left += 1 }
        window.contentView?.addSubview(field)
        window.orderFrontRegardless()
        XCTAssertTrue(window.makeFirstResponder(field))
        func click(_ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        // 입력란 안의 누름은 글자를 끌어 고르는 추적이 시작돼, 떼는 이벤트를 먼저 넣어 둔다.
        NSApp.postEvent(try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: 40, y: 20), modifierFlags: [], timestamp: 0,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)), atStart: true)
        window.sendEvent(try click(40, 20))
        XCTAssertEqual(left, 0)
        XCTAssertNotNil(field.currentEditor())
        window.sendEvent(try click(150, 80))
        XCTAssertEqual(left, 1)
        XCTAssertNil(field.currentEditor())
        window.orderOut(nil)
    }
}

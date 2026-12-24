import AppKit
import SwiftUI
import XCTest
@testable import NookUI

/// 윈도우 크기 조절과 기억 (#1576).
final class WindowSizingTests: XCTestCase {
    private let suite = "NookWindowSizingTests-\(ProcessInfo.processInfo.processIdentifier)"
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

    override func setUp() { defaults.removePersistentDomain(forName: suite) }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private final class Lines: ObservableObject { @Published var count = 4 }

    private struct Screen: View {
        @ObservedObject var lines: Lines
        let sizing: () -> WindowSizing?
        var body: some View {
            ResizableContent(sizing) {
                VStack(spacing: Space.none) { ForEach(0..<lines.count, id: \.self) { _ in Color.red.frame(height: 40) } }
            } footer: {
                Color.blue.frame(height: 20)
            }
        }
    }

    /// 사람이 끄는 중인 윈도우.
    private final class DraggedWindow: GlassWindow {
        var dragging = false
        override var inLiveResize: Bool { dragging }
    }

    private func open(_ lines: Lines) -> (DraggedWindow, WindowSizing) {
        let window = DraggedWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        var sizing: WindowSizing?
        window.setGlassContent(Screen(lines: lines, sizing: { sizing }))
        sizing = WindowSizing(window, key: "size", width: 300, minimum: CGSize(width: 200, height: 100), defaults: defaults)
        window.setFrameTopLeftPoint(NSPoint(x: 200, y: 800))
        sizing?.prepare()
        return (window, sizing!)
    }

    private func settle(_ window: NSWindow) {
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }

    private func content(_ window: NSWindow) -> CGSize {
        CGSize(width: window.frame.width - window.glassChrome.width, height: window.frame.height - window.glassChrome.height)
    }

    // 상황: 한 번도 조절하지 않은 화면을 열고 줄을 더한다. 기대: 버튼 줄까지 내용에 꼭 맞고, 줄이 늘면 위쪽 끝을 둔 채 아래로 늘어난다.
    func test_조절하기_전에는_내용에_맞춘다() {
        let lines = Lines(), (window, sizing) = open(lines)
        defer { window.close(); withExtendedLifetime(sizing) {} }
        let padding = Space.screen * 3
        XCTAssertEqual(content(window), CGSize(width: 300, height: 4 * 40 + 20 + padding))
        let top = window.frame.maxY
        lines.count = 6
        settle(window)
        XCTAssertEqual(content(window).height, 6 * 40 + 20 + padding)
        XCTAssertEqual(window.frame.maxY, top)
    }

    // 상황: 끝없이 긴 내용을 연다. 기대: 윈도우는 화면을 넘지 않고 안에서 스크롤한다.
    func test_내용이_길어도_화면을_넘지_않는다() throws {
        let visible = try XCTUnwrap(NSScreen.main?.visibleFrame, "화면이 없는 곳에서는 잴 수 없다")
        let lines = Lines()
        lines.count = 500
        let (window, sizing) = open(lines)
        defer { window.close(); withExtendedLifetime(sizing) {} }
        XCTAssertLessThanOrEqual(window.frame.height, visible.height)
        XCTAssertGreaterThan(window.frame.height, visible.height / 2)
    }

    // 상황: 사람이 가장자리를 끌어 크기를 조절한다. 끝났다는 알림이 올 때까지 macOS 는 조절 중이라고 답할 수 있다.
    // 기대: 끄는 동안에는 저장하지 않고 내용이 바뀌어도 크기를 건드리지 않으며, 끝나면 그 크기를 기억한다.
    func test_끌어서_조절한_크기는_끝날_때_기억한다() {
        let lines = Lines(), (window, sizing) = open(lines)
        window.dragging = true
        window.setFrame(CGRect(x: window.frame.minX, y: window.frame.minY, width: 410, height: 270), display: true)
        lines.count = 9
        settle(window)
        XCTAssertEqual(window.frame.size, CGSize(width: 410, height: 270))
        XCTAssertNil(defaults.string(forKey: "size"))
        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)
        window.dragging = false
        window.close()
        let (reopened, again) = open(Lines())
        XCTAssertEqual(reopened.frame.size, CGSize(width: 410, height: 270))
        reopened.close()
        withExtendedLifetime((sizing, again)) {}
    }

    // 상황: 화면 아래쪽에 있는 윈도우를 기억한 큰 크기로 연다. 기대: 아래가 화면을 넘지 않는다. 넘으면 저장 버튼이 보이지 않는다.
    func test_기억한_크기로_열어도_아래가_화면을_넘지_않는다() throws {
        let visible = try XCTUnwrap(NSScreen.main?.visibleFrame)
        let (window, sizing) = open(Lines())
        window.setFrame(CGRect(x: window.frame.minX, y: visible.minY, width: 400, height: visible.height - 50), display: true)
        window.close()
        let (reopened, again) = open(Lines())
        XCTAssertEqual(reopened.frame.height, visible.height - 50)
        XCTAssertGreaterThanOrEqual(reopened.frame.minY, visible.minY)
        reopened.close()
        withExtendedLifetime((sizing, again)) {}
    }

    // 상황: 사람이 크기를 조절하고(끌기 말고 윈도우 관리 앱으로 바꾼 것도 같다), 내용이 바뀌고, 닫았다가 다시 연다. 기대: 조절한 크기 그대로다. 최소보다 작게는 줄지 않는다.
    func test_조절한_크기는_내용이_바뀌거나_다시_열어도_그대로다() {
        let lines = Lines(), (window, sizing) = open(lines)
        XCTAssertTrue(window.styleMask.contains(.resizable))
        window.setFrame(CGRect(x: window.frame.minX, y: window.frame.minY, width: 420, height: 260), display: true)
        lines.count = 9
        settle(window)
        XCTAssertEqual(window.frame.size, CGSize(width: 420, height: 260))
        XCTAssertEqual(sizing.allowed(CGSize(width: 10, height: 10)),
                       CGSize(width: 200 + window.glassChrome.width, height: 100 + window.glassChrome.height))
        XCTAssertEqual(sizing.allowed(CGSize(width: 900, height: 700)), CGSize(width: 900, height: 700))
        window.close()
        let (reopened, again) = open(Lines())
        XCTAssertEqual(reopened.frame.size, CGSize(width: 420, height: 260))
        reopened.close()
        withExtendedLifetime(again) {}
    }
}

import AppKit
import SwiftUI
import XCTest
@testable import NookUI

/// 줄어든 글자의 전체 보기 (#1571).
final class TruncationTipTests: XCTestCase {
    // 상황: 이름이 다 보이는 줄과 줄어든 줄에 마우스를 올린다. 기대: 줄어든 줄에만 뜬다.
    func test_줄어든_글자에만_뜬다() {
        XCTAssertTrue(TruncationTipPanel.isTruncated(shown: 120, full: 210))
        XCTAssertFalse(TruncationTipPanel.isTruncated(shown: 120, full: 120.4))
        XCTAssertFalse(TruncationTipPanel.isTruncated(shown: 0, full: 210), "아직 자리를 재지 못했다")
    }

    // 상황: 화면 오른쪽 끝에 둔 윈도우에서 긴 이름을 본다. 기대: 화면 안에 다 보인다. 넘치면 잘린 이름을 또 보게 된다.
    func test_화면_오른쪽을_넘지_않는다() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800), size = CGSize(width: 300, height: 24)
        XCTAssertEqual(TruncationTipPanel.origin(over: CGRect(x: 100, y: 400, width: 120, height: 16), size: size, visible: screen),
                       CGPoint(x: 100 - Space.row, y: 396))
        XCTAssertEqual(TruncationTipPanel.origin(over: CGRect(x: 850, y: 400, width: 120, height: 16), size: size, visible: screen).x, 700)
    }

    // 상황: 좁은 목록에서 줄어든 이름에 마우스를 올렸다가 벗어난다. 이름에는 클릭 동작도 걸려 있다. 다 보이는 이름에도 올려 본다.
    // 기대: 줄어든 이름에서만 전체가 보이고 벗어나면 사라진다.
    func test_줄어든_이름에_마우스를_올리면_전체가_보이고_벗어나면_사라진다() throws {
        let long = "퍼블릭 콘솔 액세스 시크릿 API 비밀번호 아주 긴 이름"
        func row(_ text: String) -> some View {
            Text(text).textStyle(.emphasis).lineLimit(1).truncationTip(text, style: .emphasis).onTapGesture {}.onHover { _ in }.frame(width: 120)
        }
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 200, height: 80), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: VStack { row(long); row("짧음") })
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        wait()
        let areas = Self.areas(try XCTUnwrap(window.contentView))
        XCTAssertEqual(areas.map(\.text), [long, "짧음"])
        XCTAssertFalse(areas[0].trackingAreas.isEmpty)
        let event = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                         context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        let panel = TruncationTipPanel.shared
        areas[0].mouseEntered(with: event)
        XCTAssertFalse(panel.isVisible, "지나가는 동안에는 뜨지 않는다")
        wait()
        XCTAssertTrue(panel.isVisible)
        XCTAssertGreaterThan(panel.frame.width, 200, "줄어든 폭이 아니라 전체 폭이다")
        areas[0].mouseExited(with: event)
        XCTAssertFalse(panel.isVisible)
        areas[1].mouseEntered(with: event)
        wait()
        XCTAssertFalse(panel.isVisible)
    }

    private func wait() { RunLoop.main.run(until: Date().addingTimeInterval(Duration.tip + 0.2)) }

    private static func areas(_ view: NSView) -> [TipAreaView] {
        ((view as? TipAreaView).map { [$0] } ?? []) + view.subviews.flatMap(areas)
    }
}

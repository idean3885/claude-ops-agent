import AppKit
import SwiftUI
import XCTest
@testable import NookUI

/// 스크롤 가장자리에서 내용이 서서히 투명해진다 (#1571).
final class ScrollAreaTests: XCTestCase {
    private static let size = CGSize(width: 200, height: 160)

    /// 검은 내용을 그려 맨 윗줄 · 맨 아랫줄이 투명해졌는지 본다. 가운데는 어느 자리에서도 불투명해야 한다.
    private func fades(height: CGFloat, scrolledTo offset: CGFloat) throws -> [Bool] {
        let host = NSHostingView(rootView: ScrollArea {
            Color.black.frame(height: height)
        }.frame(width: Self.size.width, height: Self.size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        settle(host)
        let scroll = try XCTUnwrap(scrollView(in: host))
        let end = max(0, try XCTUnwrap(scroll.documentView).frame.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: min(offset, end)))
        scroll.reflectScrolledClipView(scroll.contentView)
        settle(host)
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        func alpha(_ y: Int) -> CGFloat { image.colorAt(x: image.pixelsWide / 2, y: y)?.alphaComponent ?? 0 }
        XCTAssertGreaterThan(alpha(image.pixelsHigh / 2), 0.95)
        return [0, image.pixelsHigh - 1].map { alpha($0) < 0.2 }
    }

    private func settle(_ view: NSView) {
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    // 상황: 보이는 영역보다 긴 목록을 처음 · 가운데 · 끝까지 내린다. 딱 맞는 목록도 연다.
    // 기대: 이어지는 내용이 있는 쪽만 투명해진다. 끝에서도 투명해지면 마지막 줄이 읽히지 않는다.
    func test_이어지는_내용이_있는_쪽에서만_내용이_투명해진다() throws {
        XCTAssertEqual(try fades(height: 800, scrolledTo: 0), [false, true])
        XCTAssertEqual(try fades(height: 800, scrolledTo: 200), [true, true])
        XCTAssertEqual(try fades(height: 800, scrolledTo: .greatestFiniteMagnitude), [true, false])
        XCTAssertEqual(try fades(height: Self.size.height, scrolledTo: 0), [false, false])
    }
}

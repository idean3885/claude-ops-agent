import AppKit
import SwiftUI
import XCTest
@testable import NookUI

/// 스크롤 가장자리 그라데이션 (#1558).
final class ScrollAreaTests: XCTestCase {
    private static let size = CGSize(width: 200, height: 160)

    /// 화면을 그려 맨 윗줄 · 맨 아랫줄에 덧그린 것이 있는지 본다. 가운데 열에는 내용이 없다.
    private func shades(rows: Int, scrolledTo offset: CGFloat) throws -> [Bool] {
        let host = NSHostingView(rootView: ScrollArea {
            VStack { ForEach(0..<rows, id: \.self) { row in HStack { Text("\(row)"); Spacer() } } }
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
        return [0, image.pixelsHigh - 1].map { (image.colorAt(x: image.pixelsWide / 2, y: $0)?.alphaComponent ?? 0) > 0.05 }
    }

    private func settle(_ view: NSView) {
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    // 상황: 줄이 여럿인 긴 목록을 처음 · 가운데 · 끝까지 내린다. 짧은 목록도 연다.
    // 기대: 이어지는 내용이 있는 쪽에만 그라데이션이 보인다. 내용 위치를 못 재면 어디에서도 보이지 않는다.
    func test_이어지는_내용이_있는_쪽에만_그라데이션이_보인다() throws {
        XCTAssertEqual(try shades(rows: 40, scrolledTo: 0), [false, true])
        XCTAssertEqual(try shades(rows: 40, scrolledTo: 200), [true, true])
        XCTAssertEqual(try shades(rows: 40, scrolledTo: .greatestFiniteMagnitude), [true, false])
        XCTAssertEqual(try shades(rows: 2, scrolledTo: 0), [false, false])
    }
}

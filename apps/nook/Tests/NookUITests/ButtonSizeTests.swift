import AppKit
import SwiftUI
import XCTest
@testable import NookUI

/// 글자 버튼의 크기 (docs/design/screens.md, #1571).
@MainActor
final class ButtonSizeTests: XCTestCase {
    // 상황: 주 동작 · 그 밖의 동작 · 업데이트 버튼을 나란히 둔다. 글자 길이는 제각각이다.
    // 기대: 폭은 달라도 높이는 같다. 하나만 크면 그 버튼이 가장 중요한 것으로 읽힌다.
    func test_역할과_글자가_달라도_버튼_높이는_같다() {
        let sizes = [ButtonKind.primary, .secondary, .callToAction].flatMap { kind in
            ["종료", "0.38.0 → 0.39.0 업데이트"].map { title in
                NSHostingView(rootView: Button(title) {}.buttonKind(kind).fixedSize()).fittingSize
            }
        }
        XCTAssertEqual(Set(sizes.map(\.height)).count, 1, "\(sizes)")
        XCTAssertGreaterThan(sizes[0].height, 0)
        XCTAssertGreaterThan(sizes[1].width, sizes[0].width)
    }

    // 상황: 「더 보기」 메뉴를 「수정」 · 「닫기」 버튼과 나란히 둔다.
    // 기대: 메뉴가 버튼보다 높지 않고, 글자 크기를 정하는 컨트롤 크기도 버튼과 같다.
    func test_글자_메뉴는_버튼과_같은_크기다() {
        func height(_ view: some View) -> CGFloat { NSHostingView(rootView: view.fixedSize()).fittingSize.height }
        let menu = height(MoreMenu(help: "") { MenuItem("참조 추가") {} })
        XCTAssertEqual(menu, height(Menu("더 보기") {}.menuStyle(.borderlessButton).controlSize(ButtonSize.standard)))
        XCTAssertNotEqual(menu, height(Menu("더 보기") {}.menuStyle(.borderlessButton).controlSize(.large)), "크기를 바꿔도 높이가 같으면 이 테스트가 크기를 보지 못한다")
        XCTAssertLessThanOrEqual(menu, height(Button("수정") {}.buttonKind(.secondary)))
    }
}

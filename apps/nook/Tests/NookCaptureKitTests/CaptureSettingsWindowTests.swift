import AppKit
import XCTest
@testable import NookCaptureKit

/// 캡처하지 않고 여는 도구 막대 설정 (#1552). 바꾼 값은 바로 저장되고, 예시 도구 막대와 다음 캡처의 도구 막대가 같은 값을 쓴다.
final class CaptureSettingsWindowTests: XCTestCase {
    private let suite = "NookCaptureSettingsTests"

    override func setUp() {
        ToolbarStyle.store = UserDefaults(suiteName: suite)!
        ToolbarStyle.store.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        ToolbarStyle.store.removePersistentDomain(forName: suite)
        ToolbarStyle.store = .standard
    }

    func test_설정에서_바꾼_값은_저장되어_다음_도구_막대가_쓰고_기본값으로_돌아간다() {
        let controller = CaptureSettingsWindow()
        XCTAssertEqual(controller.window?.title, "Capture 설정")
        let changed = ToolbarStyle(brightness: 0.3, opacity: 0.6)
        controller.model.style = changed
        XCTAssertEqual(ToolbarStyle.load(), changed)
        controller.model.style = .standard
        XCTAssertEqual(ToolbarStyle.load(), .standard)
    }
}

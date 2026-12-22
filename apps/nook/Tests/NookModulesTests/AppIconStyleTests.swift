import CoreGraphics
import XCTest
@testable import NookModules

/// 앱 아이콘 토큰 (#1552). 앱마다 다른 것은 그림뿐이고, 그림은 같은 자리 · 같은 크기다.
final class AppIconStyleTests: XCTestCase {
    // 상황: 모든 모듈의 그림을 가운데 맞춤한다.
    // 기대: 선 굵기까지 넣은 경계 상자의 가운데가 (0.5, 0.5)이고 긴 변이 1 이다.
    // 그림마다 좌표를 제멋대로 두면 Capture 처럼 한쪽으로 치우친 아이콘이 나온다.
    func test_모든_앱_그림은_가운데에_같은_크기로_맞춰진다() throws {
        for module in Module.all {
            let glyph = try XCTUnwrap(AppGlyph.of(module), "\(module.id) 의 그림이 없다").centered()
            let half = AppIconStyle.lineWidth / 2
            let bounds = glyph.line.boundingBoxOfPath.insetBy(dx: -half, dy: -half).union(glyph.dot.boundingBoxOfPath)
            XCTAssertEqual(bounds.midX, 0.5, accuracy: 0.02, module.id)
            XCTAssertEqual(bounds.midY, 0.5, accuracy: 0.02, module.id)
            XCTAssertEqual(max(bounds.width, bounds.height), 1, accuracy: 0.05, module.id)
        }
    }
}

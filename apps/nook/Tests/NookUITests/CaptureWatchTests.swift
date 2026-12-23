import NookModules
import XCTest
@testable import NookUI

/// 캡처하는 동안 팝오버를 닫지 않는 판단 (#1488).
final class CaptureWatchTests: XCTestCase {
    // 끝 신호를 놓치면 팝오버가 바깥을 눌러도 닫히지 않는다.
    func test_시작_신호부터_끝_신호까지만_캡처_중이다() {
        let watch = CaptureWatch()
        XCTAssertFalse(watch.isCapturing)
        ModuleSignal.captureBegan.post(.capture)
        wait { watch.isCapturing }
        XCTAssertTrue(watch.isCapturing)
        ModuleSignal.captureEnded.post(.capture)
        wait { !watch.isCapturing }
        XCTAssertFalse(watch.isCapturing)
    }

    private func wait(_ condition: () -> Bool) {
        let limit = Date().addingTimeInterval(3)
        while !condition(), Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }
}

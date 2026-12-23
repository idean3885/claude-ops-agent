import XCTest
@testable import NookMonitorKit

/// 점유율 계산 (#1562). 틀린 값도 그럴듯한 숫자로 보여 화면에서는 알 수 없다.
final class SystemUsageTests: XCTestCase {
    // 상황: 2초 사이 user 10 · system 5 · idle 80 · nice 5 틱이 흘렀다.
    // 기대: 쉬지 않은 틱의 비율 20%. 순서를 잘못 읽으면 쉬는 비율이 점유율로 보인다.
    func test_쉬지_않은_틱의_비율이_CPU_점유율이다() throws {
        XCTAssertEqual(try XCTUnwrap(CPULoad.percent(from: [100, 100, 100, 100], to: [110, 105, 180, 105])), 20, accuracy: 0.001)
    }

    // 상황: 오래 켜 둔 맥에서 32비트 틱 카운터가 넘쳐 0 부터 다시 센다.
    // 기대: 앱이 죽거나 값이 튀지 않고 흐른 만큼만 센다.
    func test_틱_카운터가_넘쳐도_흐른_만큼만_센다() throws {
        XCTAssertEqual(try XCTUnwrap(CPULoad.percent(from: [.max - 4, 0, 0, 0], to: [5, 0, 30, 0])), 25, accuracy: 0.001)
    }

    func test_흐른_틱이_없으면_값을_내지_않는다() {
        XCTAssertNil(CPULoad.percent(from: [1, 2, 3, 4], to: [1, 2, 3, 4]))
    }

    // 기대: 앱(비울 수 있는 것 제외) · 고정 · 압축 메모리만 센다. 비울 수 있는 것이 더 많아도 음수로 넘치지 않는다.
    func test_메모리는_앱_고정_압축의_합이다() throws {
        let pages = MemoryPages(anonymous: 40, purgeable: 10, wired: 15, compressed: 5)
        XCTAssertEqual(try XCTUnwrap(pages.percent(pageSize: 10, total: 1000)), 50, accuracy: 0.001)
        let purgeable = MemoryPages(anonymous: 1, purgeable: 2, wired: 10, compressed: 0)
        XCTAssertEqual(try XCTUnwrap(purgeable.percent(pageSize: 10, total: 1000)), 10, accuracy: 0.001)
    }

    // 권한 없이 실제 커널 값이 읽히고 점유율 범위 안이다.
    func test_이_맥의_값이_읽힌다() throws {
        XCTAssertEqual(try XCTUnwrap(SystemUsage.cpuTicks()).count, 4)
        let memory = try XCTUnwrap(SystemUsage.memoryPercent())
        XCTAssertTrue(memory > 0 && memory <= 100, "\(memory)")
    }
}

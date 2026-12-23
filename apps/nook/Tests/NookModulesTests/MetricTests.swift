import CoreGraphics
import XCTest
@testable import NookModules

/// 메뉴 막대의 CPU · 메모리 표시 (#1562).
final class MetricTests: XCTestCase {
    func test_잰_값은_실어_보낸_그대로_읽힌다() {
        let sample = MetricSample(cpu: 15.4, memory: 79.7)
        XCTAssertEqual(MetricSample(sample.info), sample)
    }

    // 아무 프로세스나 보낼 수 있다. 점유율이 아닌 값이 메뉴 막대에 보이면 안 된다.
    func test_점유율이_아닌_값은_읽지_않는다() {
        for bad in ["", "nan", "inf", "-1", "100.1", "글자"] {
            XCTAssertNil(MetricSample(["cpu": bad, "memory": "50"]), bad)
        }
        XCTAssertNil(MetricSample(["cpu": "50"]))
    }

    // 자릿수가 늘면 정해 둔 폭을 넘어 글자가 아이콘을 덮는다.
    func test_값은_다섯_글자를_넘지_않는다() {
        XCTAssertEqual(MetricSample(cpu: 15.44, memory: 0).text(.cpu), "15.4%")
        XCTAssertEqual(MetricSample(cpu: 99.94, memory: 0).text(.cpu), "99.9%")
        XCTAssertEqual(MetricSample(cpu: 99.96, memory: 0).text(.cpu), "100%")
        XCTAssertEqual(MetricSample(cpu: 0, memory: 100).text(.memory), "100%")
    }

    // 상황: 처음 설치했다 · 하나만 껐다 · 모두 끄고 다시 시작했다.
    // 기대: 처음에는 둘 다 보이고, 모두 끈 것은 다시 시작해도 꺼진 채다. 고른 적 없음과 섞이면 껐던 것이 다시 보인다.
    func test_항목은_따로_켜고_끄며_모두_끈_것도_남는다() {
        var selection = MetricSelection(saved: nil)
        XCTAssertEqual(selection.ordered, [.cpu, .memory])
        selection.toggle(.cpu)
        XCTAssertEqual(MetricSelection(saved: selection.saved).ordered, [.memory])
        selection.toggle(.memory)
        XCTAssertEqual(MetricSelection(saved: selection.saved).ordered, [])
        selection.toggle(.memory)
        selection.toggle(.cpu)
        XCTAssertEqual(selection.ordered, [.cpu, .memory], "켠 순서와 관계없이 같은 자리")
    }

    // 모두 끄면 Monitor 를 끝내 메모리를 쓰지 않는다. Monitor 화면을 보는 동안은 값이 보여야 해서 잰다.
    func test_보일_곳이_없을_때만_재지_않는다() {
        XCTAssertFalse(MetricSelection([]).needsMeasuring(pageOpen: false))
        XCTAssertTrue(MetricSelection([]).needsMeasuring(pageOpen: true))
        XCTAssertTrue(MetricSelection([.memory]).needsMeasuring(pageOpen: false))
    }

    // Nook 이 띄울 때 인자로 넘긴다. 주기가 어긋나면 고른 것과 다르게 재고, 프로세스 번호가 어긋나면 Nook 이 끝나도 남는다. 둘 다 화면에 드러나지 않는다.
    func test_넘긴_인자는_그대로_읽힌다() {
        for interval in MetricInterval.allCases {
            let sent = MonitorArguments(interval: interval, shell: 4321)
            XCTAssertEqual(MonitorArguments(["NookMonitor"] + sent.list), sent)
            XCTAssertEqual(MetricInterval(saved: interval.rawValue), interval)
        }
    }

    // 사용자가 정한 값이다. 기본 주기를 줄이면 메뉴 막대를 그리는 CPU 가 늘어도 화면은 그대로라 드러나지 않는다.
    func test_주기는_2초_5초_10초이고_기본은_5초다() {
        XCTAssertEqual(MetricInterval.allCases.map(\.rawValue), [2, 5, 10])
        XCTAssertEqual(MetricInterval.standard.rawValue, 5)
    }

    // 셸 번호가 없거나 프로세스 하나를 가리키지 않으면(0 · 음수 · launchd) 직접 연 것으로 보고 끝난다.
    func test_모르는_인자는_기본_주기이고_셸이_없다() {
        for bad in [["NookMonitor"], ["NookMonitor", "--interval"], ["NookMonitor", "--interval", "0", "--shell", "1"],
                    ["NookMonitor", "--interval", "글자", "--shell", "-1"], ["NookMonitor", "--shell"]] {
            XCTAssertEqual(MonitorArguments(bad).interval, .standard)
            XCTAssertNil(MonitorArguments(bad).shell)
        }
        XCTAssertEqual(MetricInterval(saved: 0), .standard, "고른 적이 없음")
    }

    // 주 동작이 없는 앱은 단축키도 시작 버튼도 없다. 한쪽만 있으면 누를 수 없는 단축키나 빈 버튼이 보인다.
    func test_단축키와_시작_버튼은_함께_있거나_함께_없다() {
        for module in Module.all { XCTAssertEqual(module.hotKey == nil, module.openTitle == nil, module.id) }
        XCTAssertNil(Module.monitor.hotKey)
    }
}

import CoreGraphics
import NookModules
import XCTest

final class WindowFitTests: XCTestCase {
    private let current = CGRect(x: 100, y: 300, width: 468, height: 428)
    private let chrome = CGSize(width: 0, height: 28)

    func test_내용이_커지면_위쪽_끝을_두고_아래로만_늘어난다() throws {
        let frame = try XCTUnwrap(WindowFit.topAnchored(current: current, chrome: chrome, content: CGSize(width: 468, height: 600)))
        XCTAssertEqual(frame.maxY, current.maxY)
        XCTAssertEqual(frame.minX, current.minX)
        XCTAssertEqual(frame.height, 628)
        XCTAssertLessThan(frame.minY, current.minY)
    }

    func test_내용이_작아지면_위쪽_끝을_두고_아래에서_줄어든다() throws {
        let frame = try XCTUnwrap(WindowFit.topAnchored(current: current, chrome: chrome, content: CGSize(width: 468, height: 200)))
        XCTAssertEqual(frame.maxY, current.maxY)
        XCTAssertEqual(frame.height, 228)
        XCTAssertGreaterThan(frame.minY, current.minY)
    }

    func test_새_프레임은_폭과_높이가_0보다_크다() throws {
        let frame = try XCTUnwrap(WindowFit.topAnchored(current: .zero, chrome: chrome, content: CGSize(width: 440, height: 300)))
        XCTAssertEqual(frame.width, 440)
        XCTAssertGreaterThan(frame.height, 0)
    }

    func test_내용_크기가_0이면_윈도우를_바꾸지_않는다() {
        XCTAssertNil(WindowFit.topAnchored(current: current, chrome: chrome, content: .zero))
        XCTAssertNil(WindowFit.topAnchored(current: current, chrome: chrome, content: CGSize(width: 0, height: 300)))
        XCTAssertNil(WindowFit.topAnchored(current: current, chrome: chrome, content: CGSize(width: 468, height: 0)))
    }

    func test_크기가_같으면_바꾸지_않는다() {
        XCTAssertNil(WindowFit.topAnchored(current: current, chrome: chrome, content: CGSize(width: 468, height: 400)))
    }

    // 상황: 지난번에 왼쪽 화면에 띄운 윈도우를, 오른쪽 화면에서 일하다가 다시 연다.
    // 기대: 오른쪽 화면 가운데로 옮긴다. 그대로 두면 보고 있지 않은 화면에 떠서 열리지 않은 것으로 보인다.
    func test_다른_화면에_있으면_쓰고_있는_화면_가운데로_옮긴다() {
        let right = CGRect(x: 1512, y: -300, width: 1920, height: 1080)
        let visible = CGRect(x: 1512, y: -300, width: 1920, height: 1050)
        let origin = WindowFit.origin(of: CGRect(x: 100, y: 200, width: 500, height: 620), on: right, visible: visible)
        XCTAssertEqual(origin, CGPoint(x: 1512 + 710, y: -300 + 215))
    }

    // 상황: 윈도우가 이미 쓰고 있는 화면에 있다.
    // 기대: 사람이 옮겨 둔 자리를 지킨다.
    func test_같은_화면이면_자리를_지킨다() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        XCTAssertNil(WindowFit.origin(of: CGRect(x: 900, y: 10, width: 500, height: 620), on: screen, visible: screen))
    }

    // 상황: 윈도우보다 작은 화면으로 옮긴다.
    // 기대: 왼쪽 아래가 화면 안에 있다. 가운데에 맞추면 양쪽이 화면 밖으로 나간다.
    func test_화면보다_커도_시작_자리는_화면_안이다() {
        let small = CGRect(x: 2000, y: 0, width: 400, height: 300)
        XCTAssertEqual(WindowFit.origin(of: CGRect(x: 0, y: 0, width: 500, height: 620), on: small, visible: small), CGPoint(x: 2000, y: 0))
    }

    // 상황: 기억해 둔 크기로 윈도우를 되살리는데, 최소보다 작거나 지금 화면(작은 모니터)보다 크다.
    // 기대: 왼쪽 위는 그대로이고 최소와 화면 사이로 맞춘다. 그대로 쓰면 단추가 잘리거나 아래가 화면 밖으로 나간다.
    func test_조절한_크기는_최소와_화면_사이로_맞춘다() {
        let current = CGRect(x: 100, y: 200, width: 500, height: 600), minimum = CGSize(width: 340, height: 320)
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 700)
        XCTAssertEqual(WindowFit.resized(current, to: CGSize(width: 400, height: 500), minimum: minimum, visible: screen),
                       CGRect(x: 100, y: 300, width: 400, height: 500))
        XCTAssertEqual(WindowFit.resized(current, to: CGSize(width: 10, height: 10), minimum: minimum, visible: screen).size, minimum)
        XCTAssertEqual(WindowFit.resized(current, to: CGSize(width: 3000, height: 3000), minimum: minimum, visible: screen).size, screen.size)
    }

    // 상황: 금고 윈도우의 크기를 조절하고 앱을 다시 켠다. 처음 켰거나 저장된 값이 깨져 있을 때도 있다.
    // 기대: 조절한 크기로 열리고, 읽을 수 없으면 기본 크기다. 0 크기로 열리면 윈도우가 보이지 않는다.
    func test_조절한_크기를_기억하고_읽을_수_없으면_기본_크기다() throws {
        let name = "nook-window-\(UUID().uuidString)", standard = CGSize(width: 500, height: 652)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(RememberedSize(key: "size", standard: standard, defaults: defaults).value, standard)
        RememberedSize(key: "size", standard: standard, defaults: defaults).remember(CGSize(width: 400, height: 520))
        XCTAssertEqual(RememberedSize(key: "size", standard: standard, defaults: defaults).value, CGSize(width: 400, height: 520))
        defaults.set("깨진 값", forKey: "size")
        XCTAssertEqual(RememberedSize(key: "size", standard: standard, defaults: defaults).value, standard)
    }
}

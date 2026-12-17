import XCTest
@testable import NookCore

/// 「입력」 첫 글자 누락: 앱이 앞에 온 것과 그 앱이 키를 받는 것은 때가 다르다.
final class FrontSettleTests: XCTestCase {
    /// 앞 앱 · 준비 상태를 시각대로 돌려 기다림이 끝난 시각과 결과를 낸다.
    private func finish(front: (TimeInterval) -> Int32? = { _ in 7 },
                        ready: (TimeInterval) -> Bool = { _ in false }) -> (at: TimeInterval, confirmed: Bool) {
        var settle = FrontSettle(target: 7, now: 0)
        for tick in 0..<1_000 {
            let now = Double(tick) * FrontSettle.pollInterval
            if case .done(let confirmed) = settle.step(front: front(now), now: now, ready: { ready(now) }) { return (now, confirmed) }
        }
        XCTFail("기다림이 끝나지 않는다")
        return (.infinity, false)
    }

    func test_준비됐다고_답해도_앞에_오자마자_입력하지_않는다() {
        let result = finish(ready: { _ in true })
        XCTAssertTrue(result.confirmed)
        XCTAssertEqual(result.at, FrontSettle.confirm, accuracy: 0.011)
    }

    func test_준비가_늦으면_준비된_뒤에_입력한다() {
        let result = finish(ready: { $0 >= 0.09 })
        XCTAssertTrue(result.confirmed)
        XCTAssertGreaterThanOrEqual(result.at, 0.09 + FrontSettle.confirm - 0.001)
        XCTAssertLessThan(result.at, FrontSettle.settle)
    }

    func test_답이_흔들리면_다시_잰다() {
        XCTAssertGreaterThanOrEqual(finish(ready: { $0 < 0.03 || $0 >= 0.1 }).at, 0.1 + FrontSettle.confirm - 0.001)
    }

    func test_답하지_않는_앱은_상한까지만_기다린다() {
        let result = finish()
        XCTAssertFalse(result.confirmed)
        XCTAssertEqual(result.at, FrontSettle.settle, accuracy: 0.011)
    }

    func test_기다리는_동안_다른_앱이_앞에_오면_다시_잰다() {
        XCTAssertGreaterThanOrEqual(finish(front: { (0.2..<0.25).contains($0) ? 1 : 7 }).at, 0.25 + FrontSettle.settle - 0.001)
        XCTAssertGreaterThanOrEqual(finish(front: { $0 < 0.5 ? 1 : 7 }, ready: { _ in true }).at, 0.5 + FrontSettle.confirm - 0.001)
    }

    func test_준비된_뒤_다른_앱에_갔다_오면_준비도_다시_잰다() {
        let away = 0.03..<0.05
        let result = finish(front: { away.contains($0) ? 1 : 7 }, ready: { _ in true })
        XCTAssertTrue(result.confirmed)
        XCTAssertGreaterThanOrEqual(result.at, away.upperBound + FrontSettle.confirm - 0.001)
    }

    func test_활성이고_윈도우가_있고_커서가_입력란일_때만_준비다() {
        func ready(_ active: Bool?, _ window: Bool, _ focus: TypingSequence.Focus<Int>) -> Bool {
            FrontSettle.isReady(active: { active }, hasWindow: { window }, focus: { focus })
        }
        XCTAssertTrue(ready(true, true, .field(1)))
        XCTAssertFalse(ready(false, true, .field(1)))
        XCTAssertFalse(ready(nil, true, .field(1)), "답하지 않는 앱")
        XCTAssertFalse(ready(true, false, .field(1)))
        XCTAssertFalse(ready(true, true, .unknown))
    }

    func test_앞에_오지_않으면_준비를_묻지_않고_상한에서_끝난다() {
        let result = finish(front: { _ in 1 }, ready: { _ in XCTFail("다른 앱이 앞일 때 물었다"); return true })
        XCTAssertFalse(result.confirmed)
        XCTAssertEqual(result.at, FrontSettle.timeout, accuracy: 0.011)
    }
}

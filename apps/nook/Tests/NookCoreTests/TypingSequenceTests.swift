import XCTest
@testable import NookCore

/// 여러 필드 타이핑에서 칸이 바뀐 것을 확인한다 (#1509).
final class TypingSequenceTests: XCTestCase {
    /// 가짜 입력 화면. Tab 을 받고 delay 뒤에 다음 칸으로 간다. Tab 이 안 되면 같은 칸이 전체 선택되어 다음 글이 앞 글을 덮는다.
    private final class Screen {
        private(set) var fields: [String]
        private(set) var clock: TimeInterval = 0
        private var current = 0
        private var moveAt: TimeInterval?
        private var selected = false
        private let tabMoves: Bool
        private let readable: Bool
        private let delay: TimeInterval

        init(count: Int, tabMoves: Bool = true, readable: Bool = true, delay: TimeInterval = 0) {
            fields = Array(repeating: "", count: count)
            self.tabMoves = tabMoves
            self.readable = readable
            self.delay = delay
        }

        private func advance() {
            guard let at = moveAt, clock >= at else { return }
            current += 1
            moveAt = nil
        }

        private func send(_ step: TypingStep) -> Bool {
            advance()
            switch step {
            case .text(let text), .paste(let text):
                fields[current] = selected ? text : fields[current] + text
                selected = false
            case .tab:
                if tabMoves { moveAt = clock + delay } else { selected = true }
            case .enter:
                break
            }
            return true
        }

        private func focus() -> TypingSequence.Focus<Int> {
            advance()
            return readable ? .field(current) : .unknown
        }

        func run(_ steps: [TypingStep]) -> TypingSequence.Outcome {
            TypingSequence.run(steps, send: send, focus: focus, wait: { self.clock += $0 })
        }
    }

    private let three: [TypingStep] = [.text("a"), .tab, .text("b"), .tab, .text("c"), .enter]

    // 상황: Tab 을 받아도 커서가 같은 입력란에 남는 앱에 필드 셋을 입력한다.
    // 기대: 첫 값만 치고 멈춘다. 이어서 치면 같은 칸의 값이 다음 값으로 바뀐다.
    func test_Tab_으로_칸이_안_바뀌면_다음_값을_치지_않는다() {
        let screen = Screen(count: 3, tabMoves: false)
        XCTAssertEqual(screen.run(three), .focusStuck)
        XCTAssertEqual(screen.fields, ["a", "", ""])
    }

    // 상황: Tab 을 받고 조금 뒤에 다음 칸으로 옮기는 화면이다.
    // 기대: 옮겨진 것을 보고 쳐서 값마다 제 칸에 들어간다.
    func test_칸이_늦게_바뀌면_기다렸다가_친다() {
        let screen = Screen(count: 3, delay: 0.2)
        XCTAssertEqual(screen.run(three), .typed)
        XCTAssertEqual(screen.fields, ["a", "b", "c"])
    }

    // 상황: 커서가 있는 칸을 알려 주지 않는 앱이다.
    // 기대: 멈추지 않고 잠깐 기다린 뒤 이어서 친다. 멈추면 지금까지 되던 앱의 입력이 막힌다.
    func test_칸을_읽지_못하는_앱은_잠깐_기다리고_이어서_친다() {
        let screen = Screen(count: 3, readable: false, delay: 0.1)
        XCTAssertEqual(screen.run(three), .typed)
        XCTAssertEqual(screen.fields, ["a", "b", "c"])
    }

    // 상황: 마지막 값 뒤에 Tab 이 있는 항목을 Tab 이 안 되는 앱에 입력한다.
    // 기대: 뒤에 칠 값이 없으니 입력을 마친 것이다.
    func test_뒤에_칠_값이_없는_Tab_은_확인하지_않는다() {
        let screen = Screen(count: 1, tabMoves: false)
        XCTAssertEqual(screen.run([.text("a"), .tab, .enter]), .typed)
        XCTAssertEqual(screen.clock, 0)
    }

    // 상황: 칸이 안 바뀌어 입력을 멈췄다.
    // 기대: 멈춘 사유와 푸는 길(앱 다시 열기 · 조회 화면의 복사)을 알린다.
    func test_멈추면_푸는_길을_알린다() throws {
        let notice = try XCTUnwrap(InputDecision.focusStuck.notice())
        XCTAssertEqual(notice.title, "입력을 멈췄습니다.")
        XCTAssertTrue(notice.detail.contains("다시 열"))
        XCTAssertTrue(notice.detail.contains("「복사」"))
    }
}

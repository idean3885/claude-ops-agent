import Foundation

/// 타이핑 단계를 순서대로 보낸다. Tab 뒤에 칠 값이 남았으면 커서가 다음 입력란으로 옮겨졌는지 보고 나서 친다 (#1509).
/// 앱이 Tab 을 처리하지 못하는 상태면 커서가 같은 칸에 남아, 다음 값이 앞 값을 덮거나 암호가 보이는 칸에 들어간다.
public enum TypingSequence {
    public enum Outcome: Equatable {
        case typed
        case eventFailed
        /// Tab 뒤에도 커서가 같은 입력란에 있다. 남은 값은 치지 않았다.
        case focusStuck
    }

    /// 커서가 있는 자리. 텍스트 입력란으로 읽힐 때만 field 다.
    /// 칸 정보를 내지 않는 앱은 Tab 뒤에도 같은 자리(윈도우 · 웹 영역)로 읽혀, 그것으로 멈추면 되던 입력이 막힌다.
    public enum Focus<Element: Equatable>: Equatable {
        case field(Element)
        case unknown
    }

    /// 칸이 바뀌기를 기다리는 상한과 다시 보는 간격. 읽지 못하는 앱에서는 settle 만큼 기다리고 이어서 친다.
    static let moveTimeout: TimeInterval = 0.5
    static let pollInterval: TimeInterval = 0.01
    static let settle: TimeInterval = 0.15

    public static func run<Element: Equatable>(_ steps: [TypingStep], send: (TypingStep) -> Bool,
                                               focus: () -> Focus<Element>, wait: (TimeInterval) -> Void) -> Outcome {
        for (index, step) in steps.enumerated() {
            let checksMove = step == .tab && steps[(index + 1)...].contains(where: \.isText)
            let before = checksMove ? focus() : .unknown
            guard send(step) else { return .eventFailed }
            guard checksMove else { continue }
            guard case .field = before else {
                wait(settle)
                continue
            }
            guard moved(from: before, focus: focus, wait: wait) else { return .focusStuck }
        }
        return .typed
    }

    /// 상한까지 같은 입력란이면 false. 마지막에 입력란으로 읽히지 않으면 옮겨진 것으로 본다(버튼 같은 자리로 갔다).
    private static func moved<Element: Equatable>(from before: Focus<Element>, focus: () -> Focus<Element>,
                                                  wait: (TimeInterval) -> Void) -> Bool {
        var now = focus()
        for _ in 0..<Int((moveTimeout / pollInterval).rounded()) {
            if case .field = now, now != before { return true }
            wait(pollInterval)
            now = focus()
        }
        return now != before
    }
}

private extension TypingStep {
    var isText: Bool {
        switch self {
        case .text, .paste: return true
        case .tab, .enter: return false
        }
    }
}

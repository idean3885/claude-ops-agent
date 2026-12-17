import Foundation

/// 「입력」 뒤 대상 앱이 키를 받을 준비가 될 때까지 기다린다 (첫 글자 누락).
/// 시스템은 앱이 앞에 왔다고 먼저 알리고, 그 앱의 윈도우와 입력란은 그 뒤에 키를 받기 시작한다(실측 최대 0.09초).
/// 그래서 앞에 왔다는 신호만으로 보내지 않고, 대상 앱이 스스로 준비됐다고 답한 뒤 보낸다. 답하지 않는 앱은 settle 까지만 기다린다.
public struct FrontSettle {
    public enum Step: Equatable {
        case wait
        /// 기다림이 끝났다. 입력해도 되는지는 InputDecision 이 지금 앞 앱으로 다시 판정한다.
        /// confirmed 는 대상 앱이 준비됐다고 답했는지다.
        case done(confirmed: Bool)
    }

    /// 준비됐다는 답이 이어져야 하는 시간.
    public static let confirm: TimeInterval = 0.05
    /// 답하지 않는 앱에서 대상 앱이 이어서 앞에 있어야 하는 시간. 실측 최대치의 세 배쯤이다.
    public static let settle: TimeInterval = 0.3
    /// 대상 앱이 앞에 오지 않을 때 그만 기다리는 상한.
    public static let timeout: TimeInterval = 1.0
    public static let pollInterval: TimeInterval = 0.01

    private let target: Int32
    private let startedAt: TimeInterval
    private var frontSince: TimeInterval?
    private var readySince: TimeInterval?

    public init(target: Int32, now: TimeInterval) {
        self.target = target
        startedAt = now
    }

    /// 대상 앱이 준비됐는지: 스스로 활성이라고 답하고, 포커스된 윈도우가 있고, 커서가 입력란에 있다. 하나라도 아니면 나머지는 묻지 않는다.
    public static func isReady<Element: Equatable>(active: () -> Bool?, hasWindow: () -> Bool,
                                                   focus: () -> TypingSequence.Focus<Element>) -> Bool {
        guard active() == true, hasWindow(), case .field = focus() else { return false }
        return true
    }

    /// 기다리는 동안 다른 앱이 앞에 오면 처음부터 다시 잰다. ready 는 대상 앱이 앞에 있을 때만 읽는다.
    public mutating func step(front: Int32?, now: TimeInterval, ready: () -> Bool) -> Step {
        guard front == target else {
            frontSince = nil
            readySince = nil
            return now - startedAt >= Self.timeout ? .done(confirmed: false) : .wait
        }
        let since = frontSince ?? now
        frontSince = since
        if ready() {
            let confirmedSince = readySince ?? now
            readySince = confirmedSince
            if now - confirmedSince >= Self.confirm { return .done(confirmed: true) }
        } else {
            readySince = nil
        }
        return now - since >= Self.settle ? .done(confirmed: false) : .wait
    }
}

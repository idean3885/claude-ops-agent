import Darwin
import Dispatch
import Foundation

/// 셸이 필요한 동안만 띄워 두는 앱 (#1562). 필요 없으면 끝내 메모리를 쓰지 않는다. 메인 스레드에서만 부른다.
/// 띄우는 일은 macOS(LaunchServices)가 한다. 셸의 자식으로 띄우면 앱이 자기 macOS 권한을 갖지 못하고 셸의 것을 물려받는다.
/// 화면 코드가 없는 앱은 macOS 가 뜬 것도 끝난 것도 알려 주지 않는다(실측 2026-12-23, macOS 26.5). 뜬 것은 앱의 첫 신호로 알고(started), 끝난 것은 프로세스 번호로 지켜본다.
public final class OnDemandApp {
    /// 띄워 달라고 한다. 띄우지 못한 것을 알게 되면 failed 를 메인 스레드에서 부른다.
    public typealias Launch = (_ arguments: [String], _ failed: @escaping () -> Void) -> Void

    private enum State {
        case idle
        case launching([String], limit: Timer)
        case running([String], pid_t, DispatchSourceProcess)
        /// 끝내는 중. 끝나기 전에 다시 필요해지면 끝난 뒤 새로 띄운다.
        case stopping(pid_t, DispatchSourceProcess)
    }

    private let launch: Launch
    private let launchLimit: TimeInterval
    /// 끝났고 바로 다시 띄우지 않는다.
    public var onEnd: (() -> Void)?
    private var state = State.idle
    private var wanted: [String]?
    /// 마지막으로 끝난 것. 끝나기 전에 보낸 신호가 늦게 와도 다시 떠 있는 것으로 보지 않는다.
    private var lastEnded: pid_t?

    /// launchLimit 안에 started 가 오지 않으면 띄우지 못한 것으로 본다.
    public init(launchLimit: TimeInterval = 10, launch: @escaping Launch) {
        self.launchLimit = launchLimit
        self.launch = launch
    }

    public var isRunning: Bool { if case .idle = state { return false } else { return true } }

    /// 이 인자로 떠 있게 한다. nil 이면 끝낸다. 인자가 바뀌면 끝난 것을 확인하고 새로 띄워, 둘이 함께 떠 있지 않는다.
    public func keep(_ arguments: [String]?) {
        wanted = arguments
        switch state {
        case .idle:
            if let arguments { start(arguments) }
        case .running(let current, let pid, let source) where current != arguments:
            state = .stopping(pid, source)
            kill(pid, SIGTERM)
        case .launching, .running, .stopping:
            break
        }
    }

    private func start(_ arguments: [String]) {
        let limit = Timer(timeInterval: launchLimit, repeats: false) { [weak self] in self?.failed($0) }
        RunLoop.main.add(limit, forMode: .common)
        state = .launching(arguments, limit: limit)
        launch(arguments) { [weak self] in self?.failed(limit) }
    }

    private func failed(_ attempt: Timer) {
        guard case .launching(_, let limit) = state, limit === attempt else { return }
        limit.invalidate()
        state = .idle
        onEnd?()
    }

    /// 앱이 떴다. 부르는 쪽은 이 번호가 정말 그 앱인지 macOS 에 확인한 뒤에 부른다. 여러 번 불러도 된다.
    /// 띄우지 못한 것으로 본 뒤에 늦게 뜬 것도 받아, 필요 없으면 끝낸다. 버려 두면 아무도 끝내지 않는다.
    public func started(_ pid: pid_t) {
        guard pid > 1, pid != lastEnded else { return }
        var arguments: [String] = []
        switch state {
        case .idle: break
        case .launching(let current, let limit):
            limit.invalidate()
            arguments = current
        case .running, .stopping: return
        }
        let source = ProcessExit.watch(pid) { [weak self] in self?.ended(pid) }
        state = .running(arguments, pid, source)
        // 뜨는 동안 필요 없어졌거나 인자가 바뀌었다.
        keep(wanted)
    }

    /// 스스로 끝난 것은 다시 띄우지 않는다. 띄우자마자 끝나는 앱을 끝없이 되풀이하지 않게 다음 keep 까지 기다린다.
    private func ended(_ pid: pid_t) {
        lastEnded = pid
        switch state {
        case .stopping(pid, _):
            state = .idle
            if let wanted { start(wanted) } else { onEnd?() }
        case .running(_, pid, _):
            state = .idle
            onEnd?()
        default:
            break
        }
    }
}

/// 다른 프로세스가 끝난 것을 안다. 강제로 끝나도 알고, 주기적으로 확인하지 않아 기다리는 동안 CPU 를 쓰지 않는다.
public enum ProcessExit {
    /// 돌려받은 것을 놓으면 지켜보지 않는다. 이미 끝난 프로세스면 곧바로 부른다. 메인 스레드에서 한 번만 부른다.
    public static func watch(_ pid: pid_t, _ handler: @escaping () -> Void) -> DispatchSourceProcess {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        var called = false
        let once = {
            guard !called else { return }
            called = true
            handler()
        }
        source.setEventHandler(handler: once)
        source.resume()
        // 지켜보기 전에 끝났으면 알림이 오지 않는다.
        if kill(pid, 0) != 0, errno == ESRCH { DispatchQueue.main.async(execute: once) }
        return source
    }
}

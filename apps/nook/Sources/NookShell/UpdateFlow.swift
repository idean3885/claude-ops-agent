import AppKit
import NookModules
import UserNotifications

/// 업데이트 버튼의 진행 (#1470, #1525). 최신 릴리즈 확인 → 작업을 깨움 → 상태 파일을 읽음 → 결과를 한 번 알림. 화면에 보일 문구는 ShellModel 에 둔다.
/// 앱은 설치 명령을 띄우지 않는다. launchd 가 띄운 작업이 받아서 설치하고 이 앱을 새 앱으로 바꾼다.
final class UpdateFlow {
    /// 확인 중 · 요청 뒤 결과가 나기 전에는 버튼을 다시 내지 않는다.
    private enum State { case idle, checking, requested }
    private static let pollInterval: TimeInterval = 1

    private let model: ShellModel
    private let watch = UpdateWatch()
    private var state = State.idle
    /// 결과를 기다리는 중이면 있다.
    private var wait: UpdateWait?
    private var timer: Timer?
    private var releaseTimer: Timer?
    private var isFetching = false
    /// 사람이 「업데이트 확인」을 눌러 결과를 기다린다. 진행 중이던 자동 확인의 결과로도 답한다 (#1558).
    private var isAsked = false
    /// 버전 자리의 문구가 「업데이트 확인」의 답이다. 홈을 다시 열거나 새 버전이 나오면 지운다.
    private var showsAnswer = false
    private var justUpdated = false
    private var wakeObserver: NSObjectProtocol?
    private static let wakeDelay: TimeInterval = 10
    private enum Key {
        static let checkedAt = "updateCheckedAt"
        static let latest = "updateLatest"
        static let notified = "updateNotified"
    }

    init(model: ShellModel) { self.model = model }

    /// 공개된 최신 버전을 켤 때 바로, 켜져 있는 동안 한 시간마다 본다. 잠자는 동안 타이머는 멈추므로 깨어날 때도 본다. 실패하면 다음 차례에 다시 본다.
    func watchReleases() {
        releaseTimer = Timer.scheduledTimer(withTimeInterval: ReleaseCheck.tick, repeats: true) { [weak self] _ in
            self?.fetch(ifOlderThan: ReleaseCheck.interval)
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // 깨어난 직후에는 네트워크가 아직 붙지 않는다.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.wakeDelay) { self?.fetch(ifOlderThan: ReleaseCheck.interval) }
        }
        fetch(ifOlderThan: 0)
    }

    private func fetch(ifOlderThan interval: TimeInterval) {
        let defaults = UserDefaults.standard
        guard !isFetching, ReleaseCheck.isDue(last: defaults.object(forKey: Key.checkedAt) as? Date, now: Date(), after: interval) else { return }
        isFetching = true
        AppUpdater.fetchLatest { [weak self] release in
            guard let self else { return }
            self.isFetching = false
            guard let release else { return self.answer(failed: true) }
            defaults.set(Date(), forKey: Key.checkedAt)
            defaults.set(release.version.description, forKey: Key.latest)
            self.offer()
            self.answer(failed: false)
            self.tellOnce()
        }
    }

    /// 「업데이트 확인」 (#1558): 간격과 관계없이 바로 보고 결과를 버전 자리에 보인다.
    func ask() {
        guard state == .idle, !isAsked else { return }
        isAsked = true
        model.updateNotice = nil
        model.updateProgress = "새 버전을 확인하는 중"
        fetch(ifOlderThan: 0)
    }

    private func answer(failed: Bool) {
        guard isAsked else { return }
        isAsked = false
        // 기다리는 사이 업데이트를 시작했으면 그 진행을 덮지 않는다.
        guard state == .idle else { return }
        model.updateProgress = nil
        showsAnswer = failed || newer == nil
        if failed {
            model.updateNotice = "새 버전을 확인하지 못했습니다. 인터넷 연결을 확인하세요"
        } else if newer == nil {
            model.updateNotice = "최신 버전입니다 · \(AppUpdater.installedVersion ?? "-")"
        }
    }

    private func clearAnswer() {
        guard showsAnswer else { return }
        showsAnswer = false
        model.updateNotice = nil
    }

    private var newer: AppUpdate? {
        AppUpdate.offer(installed: AppUpdater.installedVersion, available: UserDefaults.standard.string(forKey: Key.latest))
    }

    /// 버전마다 한 번만 알린다. 그 뒤로는 홈의 버튼으로만 보인다.
    private func tellOnce() {
        guard let newer, UserDefaults.standard.string(forKey: Key.notified) != newer.available.description else { return }
        UserDefaults.standard.set(newer.available.description, forKey: Key.notified)
        notify(title: "Nook 새 버전 \(newer.available.description)", body: "상단 바의 Nook › 홈에서 업데이트하세요")
    }

    /// 팝오버를 열 때마다 본다.
    func check() {
        clearAnswer()
        offer()
        fetch(ifOlderThan: ReleaseCheck.intervalOnOpen)
    }

    private func offer() {
        model.available = state == .idle ? newer : nil
        if model.available != nil { clearAnswer() }
    }

    func start() {
        guard state == .idle else { return }
        state = .checking
        showsAnswer = false
        model.available = nil
        model.updateProgress = "새 버전을 확인하는 중"
        model.updateNotice = nil
        AppUpdater.request { [weak self] outcome in self?.finish(outcome) }
    }

    private func finish(_ outcome: AppUpdater.Outcome) {
        state = .idle
        model.updateProgress = nil
        switch outcome {
        case .started(let request):
            state = .requested
            wait = UpdateWait(request: request.id, since: Date())
            showProgress()
            startTimer()
        case .upToDate:
            UserDefaults.standard.removeObject(forKey: Key.latest)
            model.updateNotice = nil
        case .releaseUnknown:
            model.updateNotice = "새 버전을 확인하지 못했습니다. 인터넷 연결을 확인한 뒤 다시 누르세요"
        case .requestFailed:
            model.updateNotice = "업데이트를 시작하지 못했습니다. 다시 누르세요"
        }
        offer()
    }

    /// 지금 하는 일을 보인다. 작업이 아직 적지 않았으면 첫 단계다.
    private func showProgress() {
        model.updateProgress = (watch.stage ?? .downloading).text
        model.updateNotice = nil
    }

    /// 앱이 시작할 때 부른다. 방금 누른 업데이트로 다시 시작한 것이면 true 다. 부른 쪽이 홈을 열어 끝난 것을 보인다.
    func resume() -> Bool {
        poll()
        return state == .requested || justUpdated
    }

    /// 시작할 때 한 번 읽고, 요청했거나 진행 중인 동안만 주기적으로 읽는다. 성공하면 설치 명령이 이 앱을 내리고 새 앱이 이어서 읽는다.
    func poll() {
        let (progress, toNotify) = watch.poll()
        if let wait, wait.isLost(progress, now: Date()) {
            stopWaiting()
            model.updateNotice = "업데이트가 중간에 끊겼습니다. 다시 누르세요"
            return
        }
        switch progress {
        case .none:
            break
        case .running:
            if wait == nil { wait = UpdateWait(request: nil, since: Date()) }
            state = .requested
            showProgress()
            model.available = nil
            startTimer()
        case .finished(let status):
            if let wait, !wait.matches(status) { break }
            if state == .requested { stopWaiting() }
            if let toNotify { announce(toNotify) }
        }
    }

    private func stopWaiting() {
        state = .idle
        wait = nil
        timer?.invalidate()
        timer = nil
        model.updateProgress = nil
        offer()
    }

    private func announce(_ status: UpdateStatus) {
        let log = (status.log as NSString).abbreviatingWithTildeInPath
        if status.state == .succeeded {
            let version = "버전 \(status.version ?? AppUpdater.installedVersion ?? "-")"
            justUpdated = true
            // 홈에는 적지 않는다. 버전 자리에 새 버전이 보이고, 문구를 두면 지울 때를 놓쳐 계속 남는다 (#1562).
            model.updateNotice = nil
            notify(title: "Nook 업데이트를 마쳤습니다", body: version)
            ShellLog.result("update-result", code: "succeeded")
        } else {
            model.updateNotice = status.reasonText
            notify(title: "Nook 을 업데이트하지 못했습니다", body: "\(status.reasonText) · 기록 \(log)")
            ShellLog.result("update-result", code: "failed")
        }
    }

    /// 알림 권한은 처음 알릴 때 macOS 가 한 번 묻는다. 꺼져 있으면 팝오버의 문구만 남는다.
    private func notify(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { allowed, _ in
            guard allowed else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in self?.poll() }
    }
}

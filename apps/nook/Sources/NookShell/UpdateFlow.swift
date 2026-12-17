import AppKit
import NookModules
import UserNotifications

/// 업데이트 버튼의 진행 (#1470). 출처 대조 → 작업을 깨움 → 상태 파일을 읽음 → 결과를 한 번 알림. 화면에 보일 문구는 ShellModel 에 둔다.
/// 앱은 설치 명령을 띄우지 않는다. launchd 가 띄운 작업이 설치 명령을 실행하고 이 앱을 새 앱으로 바꾼다.
final class UpdateFlow {
    /// 대조 중 · 요청 뒤 결과가 나기 전에는 버튼을 다시 내지 않는다.
    private enum State { case idle, verifying, requested }
    private static let pollInterval: TimeInterval = 2

    private let model: ShellModel
    private let watch = UpdateWatch()
    private var state = State.idle
    /// 이 앱이 쓴 요청의 이름(요청 시각). 상태 파일이 아직 이전 요청을 가리키면 작업이 시작되기 전이다.
    private var pendingRequest: String?
    private var timer: Timer?
    private var releaseTimer: Timer?
    private var isFetching = false
    /// 명령을 복사했다는 문구는 팝오버를 다시 열면 지운다.
    private var showsCopied = false
    private static let releaseInterval: TimeInterval = 60 * 60
    private enum Key {
        static let checkedAt = "updateCheckedAt"
        static let latest = "updateLatest"
        static let notified = "updateNotified"
    }

    init(model: ShellModel) { self.model = model }

    /// 공개된 최신 버전을 하루에 한 번 본다. 앱은 오래 켜져 있으므로 한 시간마다 때가 됐는지 확인한다. 실패하면 다음 시간에 다시 본다.
    func watchReleases() {
        releaseTimer = Timer.scheduledTimer(withTimeInterval: Self.releaseInterval, repeats: true) { [weak self] _ in self?.fetchIfDue() }
        fetchIfDue()
    }

    private func fetchIfDue() {
        let defaults = UserDefaults.standard
        guard !isFetching, ReleaseCheck.isDue(last: defaults.object(forKey: Key.checkedAt) as? Date, now: Date()) else { return }
        isFetching = true
        AppUpdater.fetchLatest { [weak self] version in
            guard let self else { return }
            self.isFetching = false
            guard let version else { return }
            defaults.set(Date(), forKey: Key.checkedAt)
            defaults.set(version.description, forKey: Key.latest)
            self.offer()
            self.tellOnce()
        }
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
        if showsCopied {
            showsCopied = false
            model.updateNotice = nil
        }
        offer()
        fetchIfDue()
    }

    /// 플러그인 설치본이 더 높으면 바로 업데이트하는 버튼, 아니면 공개된 새 버전을 안내한다.
    private func offer() {
        model.available = state == .idle ? AppUpdater.check() : nil
        model.newer = state == .idle && model.available == nil ? newer : nil
        model.waitsForPlugin = AppUpdater.usesPlugin
    }

    /// 업데이트 명령을 복사한다. 붙여 넣어 실행하는 것은 사람이 한다.
    func copyCommand() {
        CommandClipboard.copyUpdateCommand(repository: AppUpdater.repository)
        showsCopied = true
        model.updateNotice = "명령을 복사했습니다. 터미널에 붙여 넣어 실행하세요"
        ShellLog.result("update-command", code: "copied")
    }

    func start() {
        guard state == .idle else { return }
        state = .verifying
        model.available = nil
        model.newer = nil
        model.updateNotice = "릴리스와 출처를 대조하는 중"
        AppUpdater.verifyAndRequest { [weak self] outcome in self?.finish(outcome) }
    }

    private func finish(_ outcome: AppUpdater.Outcome) {
        state = .idle
        switch outcome {
        case .started(let request):
            state = .requested
            pendingRequest = request.id
            model.updateNotice = "업데이트 요청함 \(Self.clockFormatter.string(from: request.requestedAt)) · 서명 확인이 한 번 뜹니다"
            startTimer()
        case .sourceDiffers:
            model.updateNotice = "출처가 릴리스와 달라 업데이트하지 않았습니다"
        case .releaseUnverified:
            model.updateNotice = "릴리스를 확인하지 못해 업데이트하지 않았습니다"
        case .requestFailed:
            model.updateNotice = "요청을 쓰지 못해 업데이트하지 않았습니다"
        }
        check()
    }

    /// 시작할 때 한 번 읽고, 요청했거나 진행 중인 동안만 주기적으로 읽는다. 성공하면 설치 명령이 이 앱을 내리고 새 앱이 이어서 읽는다.
    func poll() {
        let (progress, toNotify) = watch.poll()
        switch progress {
        case .none:
            break
        case .running:
            state = .requested
            model.updateNotice = "업데이트 중 · 서명 확인이 한 번 뜹니다"
            model.available = nil
            model.newer = nil
            startTimer()
        case .finished(let status):
            if let pendingRequest, status.request != pendingRequest { break }
            if state == .requested {
                state = .idle
                pendingRequest = nil
                timer?.invalidate()
                timer = nil
                check()
            }
            if let toNotify { announce(toNotify) }
        }
    }

    private func announce(_ status: UpdateStatus) {
        let log = (status.log as NSString).abbreviatingWithTildeInPath
        if status.state == .succeeded {
            let version = "버전 \(status.version ?? AppUpdater.installedVersion ?? "-")"
            model.updateNotice = "업데이트를 마쳤습니다 · \(version)"
            notify(title: "Nook 업데이트를 마쳤습니다", body: version)
            ShellLog.result("update-result", code: "succeeded")
        } else {
            let exitCode = status.exitCode.map { " · 종료 \($0)" } ?? ""
            model.updateNotice = "업데이트하지 못했습니다 · 로그 \(log)"
            notify(title: "Nook 업데이트 실패", body: "\(status.reason ?? "-")\(exitCode) · 로그 \(log)")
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

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}

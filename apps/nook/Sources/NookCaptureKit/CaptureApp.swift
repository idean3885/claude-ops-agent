import AppKit
import NookModules

/// Nook 이 시작할 때 --standby 로 띄워 두고, Nook 의 시작 신호를 받을 때마다 캡처를 한 번 한다.
/// 누를 때마다 새로 띄우면 선택 화면이 늦게 뜬다 (#1488). Nook 이 끝나면 함께 끝난다(고정한 캡처가 있으면 마지막 것을 닫을 때).
public final class CaptureApp: NSObject, NSApplicationDelegate {
    private var session: CaptureSession?
    private var isStarting = false
    private var pins: [PinPanel] = []
    private var settingsWindow: CaptureSettingsWindow?
    private var isNookGone = false
    private var shooter: Any?
    /// 대기 중에 App Nap 으로 느려지지 않게 한다.
    private let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "화면 캡처 대기")

    private var signals: [AnyObject] = []

    public func applicationDidFinishLaunching(_ notification: Notification) {
        EmojiPalette.ignoreFnKey()
        signals = [
            ModuleSignal.open.observe(.capture) { [weak self] _ in self?.start() },
            ModuleSignal.report.observe(.capture) { [weak self] _ in self?.report() },
            // 셸의 앱 화면 톱니바퀴: 캡처하지 않고 도구 막대 설정을 연다 (#1552).
            ModuleSignal.settings.observe(.capture) { [weak self] _ in self?.openSettings() },
        ]
        NotificationCenter.default.addObserver(self, selector: #selector(prepare),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(appTerminated),
                                                          name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        if CommandLine.arguments.contains("--standby") { prepare() } else { start() }
        report()
    }

    private func report() {
        let status = CGPreflightScreenCaptureAccess()
            ? ModuleStatus(level: .ok, text: "준비됨", version: RunningApp.version)
            : ModuleStatus(level: .attention, text: "화면 녹화 권한이 꺼져 있습니다", version: RunningApp.version)
        ModuleSignal.status.post(.capture, status.info)
    }

    /// 권한이 있을 때만 화면 목록을 받아 둔다. 없으면 아무것도 묻지 않고 기다린다.
    @objc private func prepare() {
        guard #available(macOS 14.0, *), CGPreflightScreenCaptureAccess() else { return }
        Task { @MainActor in try? await screenShooter().prepare() }
    }

    @available(macOS 14.0, *)
    @MainActor
    private func screenShooter() -> ScreenShooter {
        if let shooter = shooter as? ScreenShooter { return shooter }
        let made = ScreenShooter()
        shooter = made
        return made
    }

    @objc private func appTerminated(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard app?.bundleIdentifier == NookPaths.shellBundleID else { return }
        isNookGone = true
        quitIfDone()
    }

    /// 신호 대신 앱을 다시 열어도 캡처를 시작한다.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        start()
        return false
    }

    private func openSettings() {
        if settingsWindow == nil { settingsWindow = CaptureSettingsWindow() }
        settingsWindow?.present()
    }

    private func start() {
        guard session == nil, !isStarting else { return }
        guard CGPreflightScreenCaptureAccess() else {
            askPermission()
            return
        }
        guard #available(macOS 14.0, *) else {
            tell("화면 캡처는 macOS 14 이상에서 쓸 수 있습니다", "")
            return
        }
        isStarting = true
        ModuleSignal.captureBegan.post(.capture)
        Task { @MainActor in
            defer { isStarting = false }
            do {
                let shots = try await screenShooter().shoot()
                guard !shots.isEmpty else { throw CocoaError(.featureUnsupported) }
                session = CaptureSession(shots: shots, onPin: { [weak self] in self?.pin($0, $1) }, onEnd: { [weak self] in
                    self?.session = nil
                    ModuleSignal.captureEnded.post(.capture)
                    self?.quitIfDone()
                })
            } catch {
                ModuleSignal.captureEnded.post(.capture)
                tell("화면을 캡처하지 못했습니다", error.localizedDescription)
            }
        }
    }

    private func pin(_ output: CaptureOutput, _ frame: NSRect) {
        let panel = PinPanel(output: output, frame: frame) { [weak self] closed in
            self?.pins.removeAll { $0 === closed }
            self?.quitIfDone()
        }
        pins.append(panel)
        panel.orderFrontRegardless()
    }

    private func quitIfDone() {
        if isNookGone, session == nil, pins.isEmpty { NSApp.terminate(nil) }
    }

    /// macOS 는 권한 안내를 처음 한 번만 띄운다. 그 뒤에는 설정으로 가는 길을 직접 보인다.
    private func askPermission() {
        let askedKey = "screenCaptureRequested"
        if UserDefaults.standard.bool(forKey: askedKey) {
            let alert = NSAlert()
            alert.messageText = "화면 녹화 권한이 꺼져 있습니다"
            alert.informativeText = "시스템 설정의 화면 및 시스템 오디오 녹음에서 Nook Capture 를 켠 뒤 다시 시작하세요."
            alert.addButton(withTitle: "설정 열기")
            alert.addButton(withTitle: "닫기")
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        } else {
            UserDefaults.standard.set(true, forKey: askedKey)
            _ = CGRequestScreenCaptureAccess()
        }
        // 켠 권한은 새로 뜬 프로세스에만 적용된다. 끝내 두면 다음에 Nook 이 새로 띄운다.
        if pins.isEmpty { NSApp.terminate(nil) }
    }

    private func tell(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

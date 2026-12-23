import AppKit
import NookModules

/// 화면 캡처가 진행 중인지 (#1488). 캡처는 키 입력을 가져가므로 팝오버가 「바깥을 눌렀다」로 보고 스스로 닫힌다.
/// 팝오버를 그리는 쪽이 이 값을 보고 캡처하는 동안 닫지 않는다. 다른 앱의 화면처럼 열린 그대로 찍히고 남는다.
public final class CaptureWatch {
    public private(set) var isCapturing = false
    /// 캡처가 끝났다. 캡처가 그 전 앱을 앞으로 돌려놓은 뒤에 부른다.
    public var onEnd: (() -> Void)?
    private var signals: [AnyObject] = []
    private var termination: NSObjectProtocol?

    public init() {
        signals = [
            ModuleSignal.captureBegan.observe(.capture) { [weak self] _ in self?.isCapturing = true },
            ModuleSignal.captureEnded.observe(.capture) { [weak self] _ in self?.ended() },
        ]
        // 캡처가 끝났다고 알리지 못하고 죽어도 팝오버가 닫히지 않는 상태로 남지 않게 한다.
        termination = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == Module.capture.bundleID { self?.ended() }
        }
    }

    private func ended() {
        guard isCapturing else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.isCapturing = false
            self?.onEnd?()
        }
    }

    deinit {
        if let termination { NSWorkspace.shared.notificationCenter.removeObserver(termination) }
    }
}

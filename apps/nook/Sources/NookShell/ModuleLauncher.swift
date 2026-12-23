import AppKit
@preconcurrency import NookModules
import XPC

/// 설치된 모듈을 띄우고 일을 시키는 유일한 자리 (#1488). 여는 대상은 설치 자리의 앱으로 고정한다.
/// 모듈은 Nook 번들 밖에 있고 LaunchServices 로 띄워야 macOS 권한이 셸이 아니라 모듈에 붙는다.
enum ModuleLauncher {
    /// Monitor. 보일 값이 있는 동안만 떠 있다 (#1562).
    static let monitor = OnDemandApp { arguments, failed in launch(.monitor, arguments: arguments, onFailure: failed) }

    /// Monitor 의 상태 신호를 받았다. 신호는 아무 프로세스나 보낼 수 있고 셸은 이 번호의 프로세스를 끝낸다.
    /// macOS 가 Monitor 로 아는 번호만 받는다.
    static func monitorReported(_ info: [String: String]) {
        guard let pid = MonitorArguments.sender(info), instances(.monitor).contains(where: { $0.processIdentifier == pid }) else { return }
        monitor.started(pid)
    }

    /// 셸이 시작할 때 미리 띄워 둔다. 아무것도 시작하지 않고 기다린다. launchd 가 띄우는 모듈은 부르지 않는다.
    /// 설치 명령이 먼저 띄워 둔 모듈을 또 열면 「다시 열기」로 받아 캡처를 시작한다. 떠 있으면 두고 간다.
    static func standby(_ module: Module) {
        guard !isRunning(module) else { return }
        launch(module, arguments: ["--standby"])
    }

    /// 신호를 보낸다. 받을 준비가 됐으면 바로 보내고 true 다. 아니면 띄우기만 하고, 부른 쪽이 모듈의 첫 상태 신호를 받은 뒤 다시 부른다.
    static func deliver(_ signal: ModuleSignal, to module: Module, _ info: [String: String] = [:], onFailure: @escaping () -> Void) -> Bool {
        if isReady(module) {
            send(signal, to: module, info)
            return true
        }
        if let service = module.agentService {
            wake(service)
        } else if signal == .open {
            // 인자 없이 띄우면 바로 시작한다. 신호를 기다리지 않아 한 번 빠르고, 막 뜨는 중이면 「다시 열기」로 받는다.
            launch(module, arguments: [], onFailure: onFailure)
            return true
        } else if !isRunning(module) {
            launch(module, arguments: ["--standby"], onFailure: onFailure)
        }
        return false
    }

    /// launchd 가 맡은 모듈은 앱으로 열지 않고 그 서비스를 불러 launchd 가 띄우게 한다.
    /// 앱으로 열면 launchd 는 그것을 자기 작업으로 모르고, nook 요청이 왔을 때 하나를 더 띄운다.
    private static func wake(_ service: String) {
        let connection = xpc_connection_create_mach_service(service, nil, 0)
        xpc_connection_set_event_handler(connection) { _ in }
        xpc_connection_resume(connection)
        // 내용 없는 메시지다. 받는 쪽은 모르는 메시지로 버리고, launchd 는 이 때문에 모듈을 띄운다.
        xpc_connection_send_message(connection, xpc_dictionary_create(nil, nil, 0))
        xpc_connection_send_barrier(connection) { xpc_connection_cancel(connection) }
    }

    /// 설치 자리에 있는 앱의 버전. Bundle 은 읽은 정보를 기억해 앱을 바꾼 뒤에도 이전 값을 줄 수 있어 파일을 직접 읽는다.
    static func installedVersion(_ module: Module) -> String? {
        let info = NookPaths.app(module).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: info),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return plist["CFBundleShortVersionString"] as? String
    }

    static func isRunning(_ module: Module) -> Bool { module.onDemand ? monitor.isRunning : !instances(module).isEmpty }

    private static func isReady(_ module: Module) -> Bool { instances(module).contains { $0.isFinishedLaunching } }

    private static func instances(_ module: Module) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: module.bundleID)
    }

    /// macOS 14 부터는 앞에 있는 앱이 넘겨줘야 다른 앱이 앞으로 나온다.
    static func send(_ signal: ModuleSignal, to module: Module, _ info: [String: String] = [:]) {
        if #available(macOS 14.0, *) { NSApp.yieldActivation(toApplicationWithBundleIdentifier: module.bundleID) }
        signal.post(module, info)
    }

    private static func launch(_ module: Module, arguments: [String], onFailure: @escaping () -> Void = {}) {
        let configuration = NSWorkspace.OpenConfiguration()
        // 앞으로 가져오지 않는다. 가져오면 화면을 멈추기 전에 열려 있던 메뉴가 닫힌다.
        configuration.activates = false
        configuration.arguments = arguments
        // 끝나는 중인 앞의 것을 다시 쓰면 새 인자가 전해지지 않는다. 둘이 함께 뜨는 것은 OnDemandApp 이 막는다.
        configuration.createsNewApplicationInstance = module.onDemand
        NSWorkspace.shared.openApplication(at: NookPaths.app(module), configuration: configuration) { _, error in
            guard let error else { return ShellLog.result("module-launch", module, code: "ok") }
            ShellLog.result("module-launch", module, code: ShellLog.Code(error: error))
            DispatchQueue.main.async(execute: onFailure)
        }
    }
}

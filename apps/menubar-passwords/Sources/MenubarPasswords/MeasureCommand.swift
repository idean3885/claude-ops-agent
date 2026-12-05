import AppKit
import PasswordsCore
import PasswordsKeychain

/// ADR-0051 「실측」 · 설치 스크립트용 하위 명령. 더미 값만 다루고 읽은 값은 바이트 수로만 낸다.
/// 출력은 결과(바이트 수 · 결과 코드 · 참거짓)뿐이다. 아이디 · 암호 값은 내지 않는다.
enum MeasureCommand {
    static let dummyValue = "measure-dummy-value"

    /// 실측 하위 명령이면 실행하고 종료 코드를 돌려준다. 아니면 nil.
    static func runIfRequested(_ arguments: [String]) -> Int32? {
        guard arguments.count >= 2 else { return nil }
        switch arguments[1] {
        case "--measure-put": return withHost(arguments, run: put)
        case "--measure-get": return withHost(arguments, run: get)
        case "--measure-delete": return withHost(arguments, run: delete)
        case "--measure-hotkey": return hotkey()
        case "--check-accessibility": return checkAccessibility()
        default: return nil
        }
    }

    private static func withHost(_ arguments: [String], run: (HostName) -> Int32) -> Int32 {
        guard arguments.count == 3, let host = try? HostName(normalizing: arguments[2]), host.isMeasurementReserved else {
            print("usage: \(arguments[0]) \(arguments[1]) <host ending in .invalid>")
            return 64
        }
        return run(host)
    }

    private static func put(_ host: HostName) -> Int32 {
        do {
            try KeychainCredentialStore().put(CredentialEntry(host: host, username: dummyValue, password: dummyValue))
            print("put host=\(host.value) result=ok")
            return 0
        } catch {
            print("put host=\(host.value) result=\(LogCode(error: error).text)")
            return 1
        }
    }

    private static func get(_ host: HostName) -> Int32 {
        do {
            guard let entry = try KeychainCredentialStore().get(host: host) else {
                print("get host=\(host.value) bytes=0 result=not-found")
                return 2
            }
            let byteCount = try entry.payloadJSON().count
            print("get host=\(host.value) bytes=\(byteCount) result=ok")
            return 0
        } catch {
            print("get host=\(host.value) bytes=0 result=\(LogCode(error: error).text)")
            return 1
        }
    }

    private static func delete(_ host: HostName) -> Int32 {
        do {
            try KeychainCredentialStore().delete(host: host)
            print("delete host=\(host.value) result=ok")
            return 0
        } catch {
            print("delete host=\(host.value) result=\(LogCode(error: error).text)")
            return 1
        }
    }

    /// 권한 요청 윈도우를 띄우지 않고 현재 상태만 낸다. 켜져 있으면 0, 아니면 1.
    /// 판정 대상은 실행한 프로세스의 책임 프로세스다. 앱 권한을 보려면 open 으로 띄운다(터미널에서 직접 실행하면 터미널의 권한을 본다).
    private static func checkAccessibility() -> Int32 {
        let trusted = Accessibility.isTrusted(prompt: false)
        print("accessibility=\(trusted)")
        return trusted ? 0 : 1
    }

    private static func hotkey() -> Int32 {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        var callbacks = 0
        let hotKey = GlobalHotKey()
        let status = hotKey.register {
            callbacks += 1
            print("hotkey callback=\(callbacks)")
        }
        print("hotkey register=\(status) accessibility=\(AXIsProcessTrusted()) listen-event-access=\(CGPreflightListenEventAccess())")
        print("waiting 10s: press Control-Option-Command-L")
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            print("hotkey callbacks=\(callbacks)")
            application.stop(nil)
            application.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                                     timestamp: 0, windowNumber: 0, context: nil,
                                                     subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
        application.run()
        withExtendedLifetime(hotKey) {}
        return status == noErr ? 0 : 1
    }
}

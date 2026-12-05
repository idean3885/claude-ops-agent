import AppKit
import PasswordsCore
import PasswordsKeychain

/// ADR-0051 「실측」 전용 하위 명령. 더미 값만 다루고 읽은 값은 바이트 수로만 낸다.
enum MeasureCommand {
    static let dummyValue = "measure-dummy-value"

    /// 실측 하위 명령이면 실행하고 종료 코드를 돌려준다. 아니면 nil.
    static func runIfRequested(_ arguments: [String]) -> Int32? {
        guard arguments.count >= 2 else { return nil }
        switch arguments[1] {
        case "--measure-put": return withHost(arguments, run: put)
        case "--measure-get": return withHost(arguments, run: get)
        case "--measure-hotkey": return hotkey()
        default: return nil
        }
    }

    private static func withHost(_ arguments: [String], run: (HostName) -> Int32) -> Int32 {
        guard arguments.count == 3, let host = try? HostName(normalizing: arguments[2]) else {
            print("usage: \(arguments[0]) \(arguments[1]) <host>")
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

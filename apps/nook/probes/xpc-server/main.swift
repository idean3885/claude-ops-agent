// 실측 3 서버: 인자로 받은 서명 요건을 만족하는 호출자만 받는다.
import Foundation
final class Impl: NSObject, Probe { func ping(_ reply: @escaping (String) -> Void) { reply("pong") } }
final class Delegate: NSObject, NSXPCListenerDelegate {
    func listener(_ l: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        c.exportedInterface = NSXPCInterface(with: Probe.self); c.exportedObject = Impl(); c.resume(); return true
    }
}
let listener = NSXPCListener(machServiceName: "dev.nook.probe")
listener.setConnectionCodeSigningRequirement(CommandLine.arguments[1])
let d = Delegate(); listener.delegate = d; listener.resume(); RunLoop.main.run()

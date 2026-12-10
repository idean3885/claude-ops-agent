// 실측 3 클라이언트: ping 을 보내고 응답 또는 오류 코드를 낸다.
import Foundation
let c = NSXPCConnection(machServiceName: "dev.nook.probe")
c.remoteObjectInterface = NSXPCInterface(with: Probe.self)
c.invalidationHandler = { print("invalidated"); exit(1) }
c.resume()
let p = c.remoteObjectProxyWithErrorHandler { e in print("error=\((e as NSError).code)"); exit(1) } as! Probe
p.ping { print("reply=\($0)"); exit(0) }
DispatchQueue.main.asyncAfter(deadline: .now() + 5) { print("timeout"); exit(3) }
dispatchMain()

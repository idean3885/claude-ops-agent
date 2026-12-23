// Nook Capture: Nook 이 띄우는 화면 캡처 프로세스 (#1488). 번들이 따로라 화면 녹화 권한을 이 앱만 받는다.
//   --check-permission  요청 대화상자 없이 지금 권한만 낸다. 판정은 open 으로 띄워서 본다(install.sh 와 같은 이유)
import AppKit
import NookCaptureKit
import NookModules

ModuleRemoval.runIfRequested(.capture)

if CommandLine.arguments.dropFirst().first == "--check-permission" {
    print("screen=\(CGPreflightScreenCaptureAccess())")
    exit(0)
}

let application = NSApplication.shared
let captureApp = CaptureApp()
application.delegate = captureApp
application.setActivationPolicy(.accessory)
application.run()

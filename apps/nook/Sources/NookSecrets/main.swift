import AppKit
import NookModules

ModuleRemoval.runIfRequested(.secrets, VaultRemovalPrompt.run)

// 설치 명령이 손쉬운 사용 권한을 확인할 때 쓴다(install.sh). 권한 요청 윈도우를 띄우지 않고 상태만 낸다.
// 판정 대상은 실행한 프로세스의 책임 프로세스라, 설치 명령은 open 으로 띄워 앱의 권한을 본다.
if CommandLine.arguments.dropFirst().first == "--check-accessibility" {
    let trusted = Accessibility.isTrusted(prompt: false)
    print("accessibility=\(trusted)")
    exit(trusted ? 0 : 1)
}

let application = NSApplication.shared
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.setActivationPolicy(.accessory)
application.mainMenu = EditMenu.make()
application.run()

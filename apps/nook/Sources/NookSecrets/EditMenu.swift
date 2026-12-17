import AppKit
import NookCore

/// 윈도우가 열려 일반 앱인 동안 메뉴 막대에 보이는 메인 메뉴 (#1488). 윈도우 닫기와, 편집 단축키를 입력란에 전달하는 일을 한다 (#1415).
enum EditMenu {
    static func make() -> NSMenu {
        let edit = NSMenu(title: "편집")
        for command in EditCommands.all {
            let item = NSMenuItem(title: command.title, action: NSSelectorFromString(command.action), keyEquivalent: command.key)
            item.keyEquivalentModifierMask = command.shift ? [.command, .shift] : [.command]
            edit.addItem(item)
        }
        let main = NSMenu()
        // 첫 항목은 앱 메뉴 자리다. 종료는 두지 않는다: 상단 바와 에이전트 요청은 계속 받아야 하고, 편집 화면의 저장 확인을 건너뛴다.
        let app = NSMenu()
        app.addItem(NSMenuItem(title: "윈도우 닫기", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        app.addItem(NSMenuItem(title: "윈도우 모두 닫기", action: #selector(AppDelegate.closeAllWindows(_:)), keyEquivalent: "q"))
        let appItem = NSMenuItem()
        appItem.submenu = app
        main.addItem(appItem)
        let editItem = NSMenuItem()
        editItem.submenu = edit
        main.addItem(editItem)
        return main
    }
}

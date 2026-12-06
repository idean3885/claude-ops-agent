import AppKit
import PasswordsCore

/// 메뉴 막대에는 보이지 않는 메인 메뉴. 편집 단축키를 입력칸에 전달하는 일만 한다 (#1415).
enum EditMenu {
    static func make() -> NSMenu {
        let edit = NSMenu(title: "편집")
        for command in EditCommands.all {
            let item = NSMenuItem(title: command.title, action: NSSelectorFromString(command.action), keyEquivalent: command.key)
            item.keyEquivalentModifierMask = command.shift ? [.command, .shift] : [.command]
            edit.addItem(item)
        }
        let main = NSMenu()
        main.addItem(NSMenuItem())  // 첫 항목은 앱 메뉴 자리라, 빈 항목을 두어 편집 메뉴가 그 자리에 들어가지 않게 한다.
        let editItem = NSMenuItem()
        editItem.submenu = edit
        main.addItem(editItem)
        return main
    }
}

import AppKit
import NookCore

/// 항목 삭제 확인 대화상자 (#1576). 체크 박스를 켜기 전에는 「삭제」가 꺼져 있다. 판정과 문구는 DeletionConfirmation 이 정한다.
final class DeletionPrompt: NSObject {
    private var confirmation: DeletionConfirmation
    private let alert = NSAlert()

    private init(_ confirmation: DeletionConfirmation) {
        self.confirmation = confirmation
        super.init()
        alert.alertStyle = .critical
        alert.messageText = confirmation.title
        alert.informativeText = confirmation.detail
        let delete = alert.addButton(withTitle: DeletionConfirmation.button)
        delete.hasDestructiveAction = true
        // Return 으로는 지우지 못한다. 체크한 뒤에도 버튼을 눌러야 한다.
        delete.keyEquivalent = ""
        alert.addButton(withTitle: "취소").keyEquivalent = "\u{1B}"
        let checkbox = NSButton(checkboxWithTitle: DeletionConfirmation.checkbox, target: self, action: #selector(acknowledge))
        checkbox.sizeToFit()
        alert.accessoryView = checkbox
        refresh()
    }

    static func ask(_ confirmation: DeletionConfirmation) -> Bool {
        let prompt = DeletionPrompt(confirmation)
        NSApp.activate(ignoringOtherApps: true)
        return prompt.alert.runModal() == .alertFirstButtonReturn && prompt.confirmation.allowsDeletion
    }

    @objc private func acknowledge(_ sender: NSButton) {
        confirmation.acknowledged = sender.state == .on
        refresh()
    }

    private func refresh() { alert.buttons[0].isEnabled = confirmation.allowsDeletion }
}

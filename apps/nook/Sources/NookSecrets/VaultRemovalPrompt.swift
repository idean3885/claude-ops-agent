import AppKit
import NookCore

/// Secrets 를 삭제할 때 백업도 지울지 묻는다 (docs/removal-policy.md, #1565). 삭제는 이미 승인받아 다시 묻지 않는다.
/// 백업은 앱이 알아서 만든 것이라, 있는 줄 모르는 사람도 고를 수 있게 무엇이고 어디 있는지 함께 보인다.
enum VaultRemovalPrompt {
    static func run() throws {
        let removal = VaultRemoval()
        do {
            let deletesBackups = !removal.backups.isEmpty && asksToDelete(removal.backups)
            try removal.remove(deletingBackups: deletesBackups)
            AppLog.result("remove-data", host: nil, code: deletesBackups ? "with-backup" : "ok")
        } catch {
            AppLog.result("remove-data", host: nil, code: LogCode(error: error))
            throw error
        }
        if let folder = removal.missingFolder { tellMissing(folder) }
    }

    private static func asksToDelete(_ backups: [URL]) -> Bool {
        let alert = makeAlert("백업도 삭제할까요?",
                              "금고를 저장할 때마다 Secrets 가 자동으로 만들어 둔 사본입니다. 남기면 처음에 받은 복구 코드로만 다시 열 수 있습니다.\n\n"
                                  + places(backups.map { $0.deletingLastPathComponent() }))
        // 되살릴 수 없는 쪽은 Return 으로 눌리지 않게 한다.
        alert.addButton(withTitle: "백업도 삭제").keyEquivalent = ""
        alert.addButton(withTitle: "백업 남기기")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func tellMissing(_ folder: URL) {
        let alert = makeAlert("백업 폴더를 찾을 수 없습니다",
                              "연결하지 않은 디스크에 있으면 백업이 남아 있을 수 있습니다. 필요 없으면 직접 지우세요.\n\n" + places([folder]))
        alert.addButton(withTitle: "확인")
        alert.runModal()
    }

    private static func places(_ folders: [URL]) -> String {
        folders.map { "위치: " + ($0.path as NSString).abbreviatingWithTildeInPath }.joined(separator: "\n")
    }

    private static func makeAlert(_ title: String, _ text: String) -> NSAlert {
        NSApplication.shared.setActivationPolicy(.accessory)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        return alert
    }
}

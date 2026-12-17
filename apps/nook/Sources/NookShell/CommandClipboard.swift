import AppKit
import NookModules

/// 업데이트 명령을 클립보드에 넣는다. 셸에서 클립보드를 쓰는 자리는 여기 하나이고 이 명령만 쓴다(읽지 않는다).
enum CommandClipboard {
    static func copyUpdateCommand(repository: String?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(UpdateCommand.text(repository: repository), forType: .string)
    }
}

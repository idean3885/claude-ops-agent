import AppKit
import PasswordsCore

/// 앱이 생성한 새 암호를 클립보드로 넘기는 유일한 자리 (ADR-0051 클립보드 예외, #1422).
/// 입구는 생성한 새 암호와 보류 암호 둘뿐이다. 문자열을 받는 쓰기는 이 파일 안에서만 부른다.
/// 클립보드 기록 앱이 저장하지 않도록 숨김 표시(org.nspasteboard.ConcealedType)를 달고,
/// 60초 뒤 지우되 그 사이 사람이 다른 것을 복사했으면 지우지 않는다. 클립보드를 읽지 않는다.
enum SecretClipboard {
    static let clearAfter: TimeInterval = 60
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    /// 처음 등록할 때: 새 암호를 만들어 복사하고 그 값을 돌려준다(등록 화면의 암호 칸에 넣는다).
    static func copyNewPassword(rule: PasswordRule) -> String {
        let password = PasswordGenerator.make(rule: rule)
        write(password)
        return password
    }

    /// 회전 시작: 새 암호를 보류에 두고 복사한다.
    static func startRotation(_ rotation: Rotation, host: HostName, rule: PasswordRule) throws {
        write(try rotation.start(host: host) { PasswordGenerator.make(rule: rule) })
    }

    /// 보류 암호를 다시 복사한다.
    static func copyPending(_ rotation: Rotation, host: HostName) throws {
        write(try rotation.pendingPassword(host: host))
    }

    private static func write(_ value: String) {
        let board = NSPasteboard.general
        board.declareTypes([.string, concealed], owner: nil)
        board.setString(value, forType: .string)
        board.setString("", forType: concealed)
        let written = board.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + clearAfter) {
            if board.changeCount == written { board.clearContents() }
        }
    }
}

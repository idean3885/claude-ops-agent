import AppKit
import NookCore

/// 값을 클립보드로 넘기는 유일한 자리 (ADR-0051 클립보드 예외, #1422, #1466).
/// 입구는 생성한 새 암호 · 조회 화면에서 고른 금고 항목의 텍스트 필드 하나(#1507) · 새 금고의 복구 코드(#1488), 셋뿐이다. 팝오버의 회전이 없어져 보류 값 복사는 뺐다 (#1472).
/// 문자열을 받는 쓰기는 이 파일 안에서만 부른다. 화면에 입력 중인 값을 넘길 길은 없다.
/// 클립보드 기록 앱이 저장하지 않도록 숨김 표시(org.nspasteboard.ConcealedType)를 달고,
/// 60초 뒤 지우되 그 사이 사람이 다른 것을 복사했으면 지우지 않는다. 클립보드를 읽지 않는다.
enum SecretClipboard {
    static let clearAfter: TimeInterval = 60
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    /// 등록 · 수정 화면의 「생성」: 새 암호를 만들어 복사하고 그 값을 돌려준다(그 키 칸에 넣는다). 저장이 확정이다.
    static func copyNewPassword(rule: PasswordRule) -> String {
        let password = PasswordGenerator.make(rule: rule)
        write(password)
        return password
    }

    /// 조회 화면에서 고른 텍스트 필드 하나를 복사한다. 금고에서 꺼낸 칸만 받는다. 파일 키는 복사하지 않는다 (#1479).
    static func copyField(_ field: ResolvedField) {
        guard !field.isFile else { return }
        write(field.value)
    }

    /// 새 금고를 만드는 화면의 복구 코드를 복사한다. 복사할 길이 없으면 화면을 찍어 두게 되고, 그 사진은 지워지지 않는다.
    static func copyRecoveryCode(_ code: RecoveryCode) {
        write(code.grouped)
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

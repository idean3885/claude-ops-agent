import os
import NookCore
import NookKeychain

/// 로그에는 동작 이름 · 호스트 이름 · 결과 코드만 싣는다.
/// 인자 타입은 String 을 받지 않는다: 동작은 문자열 리터럴(StaticString), 호스트는 정규화를 통과한 HostName,
/// 결과 코드는 리터럴이나 정해진 원천(OSStatus · 입력 결과 · 오류 종류)으로만 만드는 LogCode 다.
/// 그래서 아이디 · 암호(String)를 그대로 넘기면 컴파일이 실패한다. HostName 은 호스트 이름 규칙을 지키는
/// 문자열로도 만들 수 있으므로, 로그 호출의 host 인자가 nil 이나 정규화된 변수 host 뿐인지는 셀프테스트가 본다.
enum AppLog {
    static let bundleID = "io.github.idean3885.nook"
    private static let logger = Logger(subsystem: bundleID, category: "app")

    static func result(_ action: StaticString, host: HostName?, code: LogCode) {
        let actionText = "\(action)"
        let hostText = host?.value ?? "-"
        logger.info("\(actionText, privacy: .public) host=\(hostText, privacy: .public) result=\(code.text, privacy: .public)")
    }
}

/// 로그 결과 코드. 문자열 리터럴(보간 없음)이나 아래 생성자로만 만든다.
struct LogCode: ExpressibleByStringLiteral {
    let text: String

    init(stringLiteral value: StaticString) { text = "\(value)" }
    init(status: OSStatus) { text = String(status) }
    init(_ outcome: KeyTyper.Outcome) { text = outcome.rawValue }

    /// 오류 종류만 남긴다. 키체인 오류는 동작 이름(코드 안 리터럴)과 상태 번호, 정규화 · 항목 검사 거부는 사유 이름,
    /// 금고 · 감싼 키 자리 · 보안 칩 · 복구 코드 오류는 사유 이름(쓰기 실패는 errno)이다.
    init(error: Error) {
        if let keychainError = error as? KeychainCredentialStore.KeychainError {
            text = "\(keychainError.operation):\(keychainError.status)"
        } else if let rejection = error as? HostName.Rejection {
            text = "rejected:\(rejection)"
        } else if let rejection = error as? VaultItem.Rejection {
            text = "item:\(rejection)"
        } else if let failure = error as? VaultFile.Failure {
            text = "vault:\(failure)"
        } else if let failure = error as? EnclaveFailure {
            text = "enclave:\(failure)"
        } else if let failure = error as? KeySlots.Failure {
            text = "key-slot:\(failure)"
        } else if let failure = error as? RecoveryCode.Failure {
            text = "recovery-code:\(failure)"
        } else if let failure = error as? KeychainReadFailure {
            text = "keychain-read:\(failure.status)"
        } else if let rejection = error as? KeychainImport.Rejection {
            text = "import:\(rejection)"
        } else if let failure = error as? PreviousUsageLog.Failure {
            text = "usage-log-remove:\(failure.code)"
        } else {
            text = "error:\(type(of: error))"
        }
    }
}

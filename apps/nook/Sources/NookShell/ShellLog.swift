import Foundation
import NookModules
import os

/// 셸 로그. 동작 이름 · 모듈 id · 결과 코드만 싣는다. 문자열을 받는 통로를 두지 않아 다른 값이 로그로 나갈 길이 없다.
enum ShellLog {
    private static let logger = Logger(subsystem: NookPaths.shellBundleID, category: "app")

    static func result(_ action: StaticString, _ module: Module? = nil, code: Code) {
        let actionText = "\(action)"
        logger.info("\(actionText, privacy: .public) module=\(module?.id ?? "-", privacy: .public) result=\(code.text, privacy: .public)")
    }

    /// 결과 코드. 문자열 리터럴(보간 없음) · 시스템 상태 번호 · 오류 번호로만 만든다.
    struct Code: ExpressibleByStringLiteral {
        let text: String

        init(stringLiteral text: StaticString) { self.text = "\(text)" }
        init(status: OSStatus) { text = String(status) }
        init(error: Error) { text = "error:\((error as NSError).code)" }
    }
}

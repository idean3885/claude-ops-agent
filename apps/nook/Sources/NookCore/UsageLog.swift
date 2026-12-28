import Foundation

/// 에이전트 실행 · 거부 한 건 (#1468). 값은 담지 않는다. 앱은 알림과 메모리의 최근 실행에만 쓰고 파일로 남기지 않는다(#1485).
/// 항목은 에이전트에 보이는 경로(찾지 못한 요청은 에이전트가 보낸 이름), 명령은 실행 파일 경로(찾지 못하면 보낸 이름)다. 인자는 담지 않는다.
public struct UsageEntry: Equatable, Codable {
    public enum Decision: String, Codable {
        case allowed
        case denied
    }

    /// 읽기 요청이 아닌 요청 (#1483). 읽기 요청은 nil 이라 이전 기록 줄과 같다.
    public enum Action: String, Codable {
        /// 쓰기 요청(nook secrets connect 의 쓰기 동작). 사람이 켠 쓰기 위임으로 실행했다.
        case write
        /// nook secrets list. 항목 목록을 봤다. 항목 자리는 「*」, 명령 자리는 「list」다.
        case list
    }

    public let time: Date
    public let item: String
    public let command: String
    public let decision: Decision
    /// 거부 사유 코드. 허용이면 nil.
    public let reason: String?
    /// 명령의 종료 코드. 거부 · 실행 시작 알림이면 nil.
    public let exitCode: Int32?
    public let callerPID: Int32
    public let action: Action?

    public init(time: Date, item: String, command: String, decision: Decision, reason: String? = nil,
                exitCode: Int32? = nil, callerPID: Int32, action: Action? = nil) {
        self.time = time
        self.item = item
        self.command = command
        self.decision = decision
        self.reason = reason
        self.exitCode = exitCode
        self.callerPID = callerPID
        self.action = action
    }
}

/// 이전 버전이 남긴 사용 기록 파일 (ADR-0053 「결정과 근거」, #1485). 사용 기록 파일은 더 쓰지 않고, 앱 시작 때 남은 파일을 지운다.
/// 읽는 곳이 없고 지우는 주기도 없이 접속 이력이 디스크에 쌓이며, 같은 사용자 권한의 공격자가 고칠 수 있어 막는 위협이 없다.
public enum PreviousUsageLog {
    public struct Failure: Error, Equatable {
        /// 지우지 못한 errno.
        public let code: Int32
    }

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Nook/usage.log")
    }

    /// 파일을 지운다. 지웠으면 true, 처음부터 없었으면 false 다. 그 밖의 실패는 던진다.
    @discardableResult
    public static func remove(at url: URL = PreviousUsageLog.defaultURL) throws -> Bool {
        if unlink(url.path) == 0 { return true }
        let code = errno
        guard code == ENOENT else { throw Failure(code: code) }
        return false
    }
}

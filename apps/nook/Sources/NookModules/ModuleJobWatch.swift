import Foundation

/// 셸이 낸 설치 · 삭제 요청 하나의 진행 (#1488). 상태 파일에는 이전 요청의 결과가 남아 있어 요청 이름이 같은 것만 본다.
public struct ModuleJobWatch: Equatable {
    public enum Progress: Equatable {
        case running
        case succeeded
        /// 사유 코드. 작업이 쓴 것이거나, 작업이 응답하지 않으면 no-response 다.
        case failed(String?)
    }

    /// 작업이 시작했다는 상태를 기다리는 시간(초). launchd 는 같은 작업을 10초 안에 다시 띄우지 않아 그보다 길어야 한다.
    static let startLimit: TimeInterval = 30
    /// 시작한 작업이 끝나기를 기다리는 시간(초).
    static let finishLimit: TimeInterval = 120
    /// 삭제는 사람이 백업을 지울지 답할 때까지 끝나지 않는다 (#1565).
    static let answerLimit: TimeInterval = 1800

    public let request: ModuleRequest
    private let submittedAt: Date

    public init(_ request: ModuleRequest, submittedAt: Date) {
        self.request = request
        self.submittedAt = submittedAt
    }

    public func progress(_ status: ModuleJobStatus?, at now: Date) -> Progress {
        let waited = now.timeIntervalSince(submittedAt)
        guard let status, status.request == request.request else {
            return waited < Self.startLimit ? .running : .failed("no-response")
        }
        switch status.state {
        case .succeeded: return .succeeded
        case .failed: return .failed(status.reason)
        case .running: return waited < (request.action == .install ? Self.finishLimit : Self.answerLimit) ? .running : .failed("no-response")
        }
    }
}

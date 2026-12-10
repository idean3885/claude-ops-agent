import Foundation
import NookCore

/// 에이전트 실행 · 거부의 기록과 알림 (ADR-0053 「흐름」 에이전트 실행 마지막 단계, #1468).
/// 사용 기록 파일에는 끝난 실행과 거부를 한 줄씩 남기고, 실행 시작과 거부마다 시스템 알림을 띄운다.
/// 알림 권한은 처음 에이전트 요청이 올 때 묻는다. 권한이 없으면 기록만 남기고 팝오버에 알림 꺼짐을 보인다.
final class AgentActivity: AgentEvents {
    private let usageLog: UsageLogFile
    private let model: StatusPopoverModel
    private let notifier: SystemNotifier
    private let originalPrompt: OriginalKeyPrompt

    init(usageLog: UsageLogFile = UsageLogFile(), model: StatusPopoverModel, notifier: SystemNotifier,
         originalPrompt: OriginalKeyPrompt) {
        self.usageLog = usageLog
        self.model = model
        self.notifier = notifier
        self.originalPrompt = originalPrompt
    }

    func started(_ entry: UsageEntry) {
        onMain {
            self.show(entry)
            self.notify(title: entry.action == .write ? "에이전트가 쓰기 명령을 실행함" : "에이전트가 명령을 실행함", entry: entry)
        }
    }

    func finished(_ entry: UsageEntry) {
        onMain {
            self.append(entry)
            self.show(entry)
        }
    }

    func denied(_ entry: UsageEntry) {
        onMain {
            self.append(entry)
            self.show(entry)
            self.notify(title: "에이전트 요청을 거부함", entry: entry)
        }
    }

    /// 항목 목록은 값이 없고 자주 불려 알림을 띄우지 않는다. 기록만 남긴다 (#1483).
    func listed(_ entry: UsageEntry) {
        onMain {
            self.append(entry)
            self.show(entry)
        }
    }

    /// 「원본 남음」 파일 키가 쓰인 실행이 성공했다. 원본을 지울지 묻는다 (#1479).
    func fileKeysWorked(_ offers: [RemainingOriginals.Offer], command: String) {
        onMain {
            self.originalPrompt.present(offers, command: command)
        }
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    private func append(_ entry: UsageEntry) {
        do {
            try usageLog.append(entry)
            AppLog.result("agent-usage-log", host: nil, code: "ok")
        } catch {
            AppLog.result("agent-usage-log", host: nil, code: LogCode(error: error))
        }
    }

    private func show(_ entry: UsageEntry) {
        model.lastAgentActivity = Self.summary(entry)
    }

    /// 알림 본문: 항목 · 명령 · 결과. 값은 없다. 쓰기 실행은 명령 앞에 「쓰기」를 붙인다 (#1483).
    static func summary(_ entry: UsageEntry) -> String {
        let name = (entry.command as NSString).lastPathComponent
        let command = entry.action == .write ? "쓰기 \(name)" : name
        let result: String
        switch (entry.decision, entry.exitCode) {
        case (.denied, _): result = "거부(\(entry.reason ?? "-"))"
        case (.allowed, nil): result = "실행 중"
        case (.allowed, let code?): result = "종료 \(code)"
        }
        return "\(clock.string(from: entry.time)) \(entry.item) · \(command) · \(result)"
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private func notify(title: String, entry: UsageEntry) {
        notifier.post(title: title, body: Self.summary(entry)) { [weak self] granted in
            self?.model.agentNotificationsAllowed = granted
        }
    }
}

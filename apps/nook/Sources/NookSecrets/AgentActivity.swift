import Foundation
import NookCore

/// 에이전트 상태 (#1468, #1485). 팝오버의 에이전트 줄과 설정의 에이전트 · 어댑터 섹션이 함께 본다. 값은 없다.
/// 최근 실행은 앱 메모리에만 두고 파일로 남기지 않는다(ADR-0053 「결정과 근거」). 앱을 끄면 사라진다.
final class AgentStatusModel: ObservableObject {
    /// 에이전트 요청(nook)을 받는가. 애드혹 서명 · launchd 밖 실행이면 받지 않는다 (#1468).
    @Published var listening = false
    /// 알림 권한. nil 이면 아직 묻지 않았다(처음 에이전트 요청 때 묻는다).
    @Published var notificationsAllowed: Bool?
    /// 최근 실행 · 거부 줄(최근 것이 앞). 시각 · 항목 · 명령 · 결과만 있다.
    @Published var recentRuns: [String] = []
    /// 고정한 실행 파일이 바뀌어 다시 확인해야 하는 어댑터 이름. 설정에서 다시 확인하면 빠진다.
    @Published var reconfirm: [String] = []

    static let recentLimit = 20

    var lastRun: String? { recentRuns.first }

    var attention: AgentAttention? {
        AgentAttention.evaluate(notificationsAllowed: notificationsAllowed, reconfirm: reconfirm)
    }

    func record(_ line: String) {
        recentRuns.insert(line, at: 0)
        if recentRuns.count > Self.recentLimit { recentRuns.removeLast(recentRuns.count - Self.recentLimit) }
    }
}

/// 에이전트 실행 · 거부의 알림과 최근 실행 (docs/design/secrets.md 「흐름」 에이전트 요청 마지막 단계, #1468).
/// 실행 시작과 거부마다 시스템 알림을 띄우고, 최근 실행은 앱 메모리에만 둔다. 파일로 남기지 않는다(#1485).
/// 알림 권한은 처음 에이전트 요청이 올 때 묻는다. 권한이 없으면 팝오버에 설정으로 가는 안내 줄이 붙는다.
final class AgentActivity: AgentEvents {
    private let model: AgentStatusModel
    private let notifier: SystemNotifier
    private let originalPrompt: OriginalKeyPrompt

    init(model: AgentStatusModel, notifier: SystemNotifier, originalPrompt: OriginalKeyPrompt) {
        self.model = model
        self.notifier = notifier
        self.originalPrompt = originalPrompt
    }

    func started(_ entry: UsageEntry) {
        onMain {
            self.show(entry)
            self.notify(title: entry.action == .write ? "에이전트가 쓰기 명령을 실행함" : "에이전트가 명령을 실행함", body: Self.summary(entry))
        }
    }

    func finished(_ entry: UsageEntry) {
        onMain {
            self.show(entry)
        }
    }

    /// 거부. 고정한 실행 파일이 바뀐 어댑터면 「다시 확인 필요」로 알리고 팝오버에 설정의 어댑터로 가는 안내 줄을 붙인다 (#1485).
    func denied(_ entry: UsageEntry) {
        onMain {
            self.show(entry)
            if entry.reason == AgentNotice.reconfirmationCode {
                let name = AgentNotice.adapterName(command: entry.command)
                if !self.model.reconfirm.contains(name) { self.model.reconfirm.append(name) }
                let notice = AgentNotice.reconfirmation(adapterName: name, item: entry.item)
                self.notify(title: notice.title, body: notice.body)
            } else {
                self.notify(title: "에이전트 요청을 거부함", body: Self.summary(entry))
            }
        }
    }

    /// 항목 목록은 값이 없고 자주 불려 알림을 띄우지 않는다. 최근 실행에만 보인다 (#1483).
    func listed(_ entry: UsageEntry) {
        onMain {
            self.show(entry)
        }
    }

    /// 어댑터가 사람만 할 수 있는 사전 조건 실패를 알렸다 (#1485). 알림(어댑터 이름 + 사유 첫 줄)을 띄우고 멈춘다.
    func preconditionFailed(_ entry: UsageEntry, reason: String) {
        onMain {
            self.show(entry)
            let notice = AgentNotice.precondition(adapterName: AgentNotice.adapterName(command: entry.command), item: entry.item,
                                                  reason: reason)
            self.notify(title: notice.title, body: notice.body)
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

    private func show(_ entry: UsageEntry) {
        model.record(Self.summary(entry))
    }

    /// 최근 실행 · 알림 본문: 항목 · 명령 · 결과. 값은 없다. 쓰기 실행은 명령 앞에 「쓰기」를 붙인다 (#1483).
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

    private func notify(title: String, body: String) {
        notifier.post(title: title, body: body) { [weak self] granted in
            self?.model.notificationsAllowed = granted
        }
    }
}

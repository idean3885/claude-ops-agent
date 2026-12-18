import AppKit
import NookCore

/// 「원본 남음」 파일 키로 에이전트 요청(nook secrets connect)이 처음 성공한 뒤 원본 파일을 지울지 묻는다 (#1479).
/// 저장 직후에는 묻지 않는다. 키가 동작하는 것을 보기 전에 원본을 지우면 잘못 담긴 키를 되돌릴 길이 없다.
/// 같은 실행에 쓰인 파일 키는 한 창에 목록으로 묻고, 기본은 「남기기」다. 지우거나 남기면 기억을 지워 다시 묻지 않는다.
final class OriginalKeyPrompt {
    private let originals: RemainingOriginals
    /// 지금 묻고 있는 것. 확인 창이 떠 있는 동안 다른 실행이 성공해도 같은 원본을 두 번 묻지 않는다.
    private var asking: [RemainingOriginal] = []

    init(originals: RemainingOriginals) {
        self.originals = originals
    }

    /// 메인 스레드에서 부른다. 앱이 앞에 있지 않아도 보이게 앱을 앞으로 가져온 뒤 경고 창을 띄운다.
    func present(_ offers: [RemainingOriginals.Offer], command: String) {
        let remembered = originals.all()
        let fresh = offers.filter { remembered.contains($0.original) && !asking.contains($0.original) }
        guard !fresh.isEmpty else { return }
        let asked = fresh.map(\.original)
        asking += asked
        defer { asking.removeAll { asked.contains($0) } }

        let alert = NSAlert()
        let names = asked.map(\.fileName).joined(separator: " · ")
        alert.messageText = "파일 키 \(names)이 동작했습니다(\((command as NSString).lastPathComponent)). 원본 파일을 지울까요?"
        alert.informativeText = asked.map(\.path).joined(separator: "\n")
            + "\n\n금고에 저장돼 있고 백업 사본에도 들어 있다. 지우면 이 맥에 평문 키 파일이 남지 않는다. 휴지통을 거치지 않고 바로 지운다. 어느 쪽을 골라도 다시 묻지 않는다."
        alert.addButton(withTitle: "남기기")
        alert.addButton(withTitle: "지우기")
        NSApp.activate(ignoringOtherApps: true)
        let decision: RemainingOriginals.Decision = alert.runModal() == .alertSecondButtonReturn ? .remove : .keep

        var notRemoved: [String] = []
        for offer in fresh {
            do {
                let outcome = try RemainingOriginals.apply(decision, to: offer, remove: { try FileManager.default.removeItem(at: $0) })
                AppLog.result("file-key-original", host: nil, code: Self.code(outcome))
                if outcome == .changed { notRemoved.append(offer.original.fileName) }
            } catch {
                AppLog.result("file-key-original", host: nil, code: LogCode(error: error))
                notRemoved.append(offer.original.fileName)
            }
        }
        do {
            try originals.forget(asked)
        } catch {
            AppLog.result("file-key-original-forget", host: nil, code: LogCode(error: error))
        }
        guard !notRemoved.isEmpty else { return }
        let notice = NSAlert()
        notice.messageText = "원본을 지우지 않았습니다."
        notice.informativeText = "\(notRemoved.joined(separator: " · ")): 원본이 없거나, 금고에 담긴 것과 내용이 다르거나, 지우지 못했다. 금고와 다른 내용은 지우지 않는다."
        notice.runModal()
    }

    private static func code(_ outcome: RemainingOriginals.Outcome) -> LogCode {
        switch outcome {
        case .kept: return "kept"
        case .removed: return "removed"
        case .changed: return "changed"
        }
    }
}

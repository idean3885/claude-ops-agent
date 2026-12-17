import Foundation
import NookModules

/// 모듈 설치 · 제거 요청을 내고 결과를 기다린다 (#1488). 셸은 요청 파일을 쓰고 상태 파일을 읽기만 한다. 일은 launchd 작업이 한다.
final class ModuleInstaller {
    private static let pollInterval: TimeInterval = 1

    private let model: ShellModel
    /// 작업이 끝났거나 응답하지 않았을 때. 설치된 모듈을 새로 읽을 때다.
    private let onEnd: () -> Void
    private var timer: Timer?

    init(model: ShellModel, onEnd: @escaping () -> Void) {
        self.model = model
        self.onEnd = onEnd
    }

    /// 한 번에 하나만 한다. 요청 파일이 하나라 겹쳐 쓰면 앞의 요청이 사라진다.
    func submit(_ action: ModuleRequest.Action, _ module: Module) {
        guard model.job == nil else { return }
        model.failure = nil
        let now = Date()
        let request = ModuleRequest(action, module, now: now)
        do {
            try request.submit()
        } catch {
            ShellLog.result("module-request", module, code: ShellLog.Code(error: error))
            model.failure = ModuleFailure(module: module, text: "요청을 쓰지 못했습니다")
            return
        }
        ShellLog.result("module-request", module, code: action == .install ? "install" : "remove")
        model.job = ModuleJobWatch(request, submittedAt: now)
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in self?.poll(module) }
    }

    private func poll(_ module: Module) {
        guard let job = model.job else { return }
        switch job.progress(ModuleJobStatus.load(), at: Date()) {
        case .running:
            return
        case .succeeded:
            ShellLog.result("module-job", module, code: "succeeded")
        case .failed(let reason):
            ShellLog.result("module-job", module, code: "failed")
            model.failure = ModuleFailure(module: module, text: Self.text(reason))
        }
        timer?.invalidate()
        timer = nil
        model.job = nil
        onEnd()
    }

    private static func text(_ reason: String?) -> String {
        switch reason {
        case "bad-request": return "요청을 읽지 못해 중단했습니다"
        case "bad-signature": return "앱의 서명이 맞지 않아 설치하지 않았습니다"
        case "copy-failed": return "앱을 설치 자리에 놓지 못했습니다"
        case "launch-failed": return "설치했지만 띄우지 못했습니다"
        case "interrupted": return "작업이 중간에 끝났습니다. 다시 시도하세요"
        case "no-response": return "작업이 응답하지 않습니다. 잠시 뒤 다시 시도하세요"
        default: return "끝내지 못했습니다. 다시 시도하세요"
        }
    }
}

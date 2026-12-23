import Foundation
import NookModules

/// 모듈 설치 · 삭제 요청을 내고 결과를 기다린다 (#1488). 셸은 요청 파일을 쓰고 상태 파일을 읽기만 한다. 일은 launchd 작업이 한다.
final class ModuleInstaller {
    private static let pollInterval: TimeInterval = 1

    private let model: ShellModel
    /// 작업이 끝났거나 응답하지 않았을 때. 설치된 모듈을 새로 읽을 때다. 삭제한 모듈이 있으면 넘긴다.
    private let onEnd: (Module?) -> Void
    private var timer: Timer?

    init(model: ShellModel, onEnd: @escaping (Module?) -> Void) {
        self.model = model
        self.onEnd = onEnd
    }

    /// 한 번에 하나만 한다. 요청 파일이 하나라 겹쳐 쓰면 앞의 요청이 사라진다. module 이 없으면 Nook 전체 삭제다 (#1565).
    func submit(_ action: ModuleRequest.Action, _ module: Module? = nil) {
        guard model.job == nil else { return }
        model.failure = nil
        model.uninstallFailure = nil
        let now = Date()
        let request = ModuleRequest(action, module, now: now)
        do {
            try request.submit()
        } catch {
            ShellLog.result("module-request", module, code: ShellLog.Code(error: error))
            show("요청을 쓰지 못했습니다", for: module)
            return
        }
        ShellLog.result("module-request", module, code: Self.code(action))
        model.job = ModuleJobWatch(request, submittedAt: now)
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in self?.poll(action, module) }
    }

    private func poll(_ action: ModuleRequest.Action, _ module: Module?) {
        guard let job = model.job else { return }
        let status = ModuleJobStatus.load()
        var removed: Module?
        switch job.progress(status, at: Date()) {
        case .running:
            return
        case .succeeded:
            ShellLog.result("module-job", module, code: "succeeded")
            if action == .remove { removed = module }
        case .failed(let reason):
            ShellLog.result("module-job", module, code: "failed")
            // 전체 삭제가 어느 앱에서 멈췄는지는 상태 파일에 있다. 응답이 없으면 이전 요청의 파일이라 보지 않는다.
            let isOurs = action == .uninstall && status?.request == job.request.request
            let stopped = isOurs ? status?.module.flatMap(Module.named) : nil
            show((stopped.map { "\($0.name): " } ?? "") + Self.text(reason), for: module)
        }
        timer?.invalidate()
        timer = nil
        model.job = nil
        onEnd(removed)
    }

    private func show(_ text: String, for module: Module?) {
        if let module { model.failure = ModuleFailure(module: module, text: text) } else { model.uninstallFailure = text }
    }

    private static func code(_ action: ModuleRequest.Action) -> ShellLog.Code {
        switch action {
        case .install: return "install"
        case .remove: return "remove"
        case .uninstall: return "uninstall"
        }
    }

    private static func text(_ reason: String?) -> String {
        switch reason {
        case "bad-request": return "요청을 읽지 못해 중단했습니다"
        case "bad-signature": return "앱의 서명이 맞지 않아 설치하지 않았습니다"
        case "copy-failed": return "앱을 설치 자리에 놓지 못했습니다"
        case "launch-failed": return "설치했지만 띄우지 못했습니다"
        case "old-app": return "이전 버전이라 삭제하지 못했습니다. 업데이트한 뒤 다시 삭제하세요"
        case "data-failed": return "저장한 내용을 지우지 못해 앱을 그대로 두었습니다. 다시 시도하세요"
        case "quit-failed": return "앱을 끝내지 못해 삭제하지 않았습니다. 다시 시도하세요"
        case "interrupted": return "작업이 중간에 끝났습니다. 다시 시도하세요"
        case "no-response": return "작업이 응답하지 않습니다. 잠시 뒤 다시 시도하세요"
        default: return "끝내지 못했습니다. 다시 시도하세요"
        }
    }
}

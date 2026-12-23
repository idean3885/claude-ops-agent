import Foundation

/// 모듈 설치 · 삭제와 Nook 전체 삭제(uninstall, #1565) 요청 (#1488). 셸은 이 요청을 파일에 쓰기만 하고 launchd 가 작업(modules.sh)을 띄운다.
/// 설치할 앱은 서명까지 마쳐 Nook 안에 들어 있어, 설치할 때 빌드하거나 서명 확인을 묻지 않는다.
public struct ModuleRequest: Equatable, Codable {
    public enum Action: String, Codable { case install, remove, uninstall }

    /// 요청을 가리키는 이름(초 단위 UTC). 상태 파일의 request 와 대조한다.
    public let request: String
    public let action: Action
    /// Nook 전체 삭제면 nil 이다.
    public let module: String?

    public init(_ action: Action, _ module: Module?, now: Date) {
        request = UpdateJobFiles.timestamp(now)
        self.action = action
        self.module = module?.id
    }

    public func submit(in support: URL = NookPaths.support) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try AtomicFile.write(try encoder.encode(self), to: support.appendingPathComponent("module-request"))
    }
}

/// 작업이 쓰는 상태 파일 한 장. 셸은 읽기만 한다.
public struct ModuleJobStatus: Equatable, Codable {
    public enum State: String, Codable { case running, succeeded, failed }

    public let state: State
    public let request: String
    public let action: String?
    /// 일한 모듈. Nook 전체 삭제가 실패했으면 삭제하지 못한 모듈이다.
    public let module: String?
    /// 실패 사유 코드(bad-request · bad-signature · copy-failed · launch-failed · old-app · data-failed · quit-failed · interrupted).
    public let reason: String?

    public static func load(from support: URL = NookPaths.support) -> ModuleJobStatus? {
        guard let data = try? Data(contentsOf: support.appendingPathComponent("module-status.json")) else { return nil }
        return try? JSONDecoder().decode(ModuleJobStatus.self, from: data)
    }
}

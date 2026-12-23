import Foundation

/// 앱이 자기 데이터를 지우는 약속 (docs/removal-policy.md, #1565). 하위 앱은 모두 main 의 첫 줄에서 이것을 부른다.
/// 앱을 끝내고, 권한을 회수하고, 앱 파일을 지우는 일은 설치 스크립트(modules.sh)가 앱마다 똑같이 한다.
/// 스크립트는 번들 정보의 NookRemovesData 를 보고, 이 약속을 모르는 이전 버전의 앱은 부르지 않는다.
public enum ModuleRemoval {
    public static let argument = "--remove-data"

    /// 삭제하러 띄운 것이면 지우고 끝낸다. 아니면 아무것도 하지 않는다.
    /// removeOwnData 는 그 앱만 아는 것(파일 · 사람에게 물을 것)을 지운다. 던지면 삭제가 멈추고 앱이 남는다.
    public static func runIfRequested(_ module: Module, _ removeOwnData: () throws -> Void = {}) {
        if let code = run(module, arguments: CommandLine.arguments, removeOwnData) { exit(code) }
    }

    /// 종료 코드. 삭제하러 띄운 것이 아니면 nil 이다.
    static func run(_ module: Module, arguments: [String], defaults: UserDefaults = .standard, _ removeOwnData: () throws -> Void) -> Int32? {
        guard arguments.dropFirst().first == argument else { return nil }
        do { try removeOwnData() } catch { return 1 }
        // 화면 설정은 앱마다 따로라 여기서 한꺼번에 지운다.
        defaults.removePersistentDomain(forName: module.bundleID)
        return 0
    }
}

import Foundation

/// 공개된 최신 버전 확인. 레포만 받아 설치한 맥에는 비교할 플러그인 설치본이 없어, 이것이 없으면 새 버전이 나와도 모른다.
/// 버전 번호 파일 하나를 인증 없이 받기만 하고 아무것도 보내지 않는다. 받아서 설치하는 일은 사람이 한다.
public enum ReleaseCheck {
    /// main 의 VERSION 은 릴리즈할 때만 오른다(scripts/bump.sh release).
    public static let url = URL(string: "https://raw.githubusercontent.com/\(ReleaseSource.repository)/main/\(ReleaseSource.appPath)/VERSION")!
    static let interval: TimeInterval = 24 * 60 * 60
    private static let longest = 32

    /// 하루에 한 번만 받는다. 시계를 앞으로 돌려 마지막 확인이 미래가 되었으면 다시 받는다.
    public static func isDue(last: Date?, now: Date) -> Bool {
        guard let last, last <= now else { return true }
        return now.timeIntervalSince(last) >= interval
    }

    /// 버전 번호가 아닌 응답(안내 화면 · 오류)은 nil 이다.
    public static func parse(_ data: Data) -> AppVersion? {
        guard data.count <= longest else { return nil }
        return String(data: data, encoding: .utf8).flatMap(AppVersion.init)
    }
}

/// 레포만 받아 설치한 사람이 터미널에 붙여 넣을 업데이트 명령.
public enum UpdateCommand {
    /// install.sh 가 적어 두는 레포 자리. 플러그인 설치본으로 설치했으면 없다.
    public static let sourceFile = "source-path"

    /// 적어 둔 레포 자리. 한 줄의 절대 경로가 아니면 쓰지 않는다.
    public static func repository(recorded: String?) -> String? {
        guard let path = recorded?.trimmingCharacters(in: .newlines), path.hasPrefix("/"),
              !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return path
    }

    /// 레포 자리를 모르거나 지웠으면 홈 폴더에 새로 받는 명령이다. 앞 단계가 실패하면 설치하지 않는다.
    public static func text(repository: String?) -> String {
        guard let repository else {
            return "cd ~ && git clone https://github.com/\(ReleaseSource.repository).git && bash claude-ops-agent/\(ReleaseSource.appPath)/scripts/install.sh"
        }
        return "git -C \(quoted(repository)) pull --ff-only && bash \(quoted("\(repository)/\(ReleaseSource.appPath)/scripts/install.sh"))"
    }

    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

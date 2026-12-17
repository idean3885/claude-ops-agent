import Foundation

/// 앱과 설치 작업이 주고받는 파일을 한 번에 바꿔 쓴다. 읽는 쪽이 쓰다 만 내용을 보지 않는다. 비밀 값은 쓰지 않는다(금고는 VaultFile 이 쓴다).
enum AtomicFile {
    static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

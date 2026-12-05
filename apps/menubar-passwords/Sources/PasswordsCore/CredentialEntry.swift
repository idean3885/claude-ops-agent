import Foundation

/// 항목: 호스트 하나에 묶인 아이디 · 암호 한 쌍. 문자열 출력에는 값을 싣지 않는다.
public struct CredentialEntry: Equatable {
    public let host: HostName
    public let username: String
    public let password: String

    public init(host: HostName, username: String, password: String) {
        self.host = host
        self.username = username
        self.password = password
    }

    private struct Payload: Codable {
        let username: String
        let password: String
    }

    /// 키체인 항목 데이터. 호스트는 계정 속성이 맡으므로 아이디 · 암호만 담는다.
    public func payloadJSON() throws -> Data {
        try JSONEncoder().encode(Payload(username: username, password: password))
    }

    public init(host: HostName, payloadJSON: Data) throws {
        let payload = try JSONDecoder().decode(Payload.self, from: payloadJSON)
        self.init(host: host, username: payload.username, password: payload.password)
    }
}

extension CredentialEntry: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private static let masked = "<masked>"

    public var description: String {
        "CredentialEntry(host: \(host.value), username: \(Self.masked), password: \(Self.masked))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["host": host.value, "username": Self.masked, "password": Self.masked])
    }
}

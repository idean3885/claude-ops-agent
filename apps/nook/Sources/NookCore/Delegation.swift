import Foundation

/// 어댑터 종류 (ADR-0053 「도메인」 어댑터, #1485). 위임을 어댑터별로 나누는 문자열 식별자다.
/// 앱에 든 어댑터(타이핑 · SSH · API 통신)는 처음부터 있고, 사람이 등록한 어댑터는 등록표의 이름을 쓴다.
public struct AdapterKind: RawRepresentable, Hashable, Codable, CodingKeyRepresentable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let typing = AdapterKind(rawValue: "typing")
    public static let ssh = AdapterKind(rawValue: "ssh")
    public static let api = AdapterKind(rawValue: "api")

    public var codingKey: CodingKey { Key(stringValue: rawValue) }

    public init?<T: CodingKey>(codingKey: T) {
        self.init(rawValue: codingKey.stringValue)
    }

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

/// 어댑터 하나에 대한 위임 (ADR-0053 「결정과 근거」 어댑터별 위임, #1483 · #1485). 사람이 편집 화면에서 정한다.
///
/// 읽기(SSH 조회 · 터널링, API 통신 GET · HEAD)는 사람이 맡긴다는 선언이고 기본으로 켠다.
/// 쓰기는 긴급일 때만 사람이 켠다. 켜는 순간 Touch ID 를 받고 30분 뒤 저절로 꺼진다. 쓰기 실행은 매번 Touch ID 를 받는다.
public struct Delegation: Equatable, Codable {
    /// AI 가 이 어댑터로 읽기 동작을 실행해도 된다. 꺼져 있으면 거부한다.
    public var read: Bool
    /// 쓰기 위임이 끝나는 시각. nil 이거나 지났으면 쓰기를 거부한다.
    public var writeUntil: Date?

    public init(read: Bool, writeUntil: Date? = nil) {
        self.read = read
        self.writeUntil = writeUntil
    }

    /// 위임을 정한 적이 없는 어댑터(#1483 이전 금고 포함)는 읽기만 맡긴다.
    public static let `default` = Delegation(read: true)

    /// 쓰기를 켠 뒤 저절로 꺼질 때까지.
    public static let writeWindow: TimeInterval = 30 * 60

    public func writeAllowed(at now: Date) -> Bool {
        guard let writeUntil else { return false }
        return now < writeUntil
    }

    /// 쓰기 위임이 남은 분(올림). 꺼져 있거나 지났으면 nil.
    public func writeMinutesLeft(at now: Date) -> Int? {
        guard let writeUntil, now < writeUntil else { return nil }
        return Int((writeUntil.timeIntervalSince(now) / 60).rounded(.up))
    }

    /// 사람이 Touch ID 를 확인한 순간 부른다. 그 시각부터 30분이다.
    public mutating func grantWrite(at now: Date) {
        writeUntil = now.addingTimeInterval(Self.writeWindow)
    }

    public mutating func revokeWrite() {
        writeUntil = nil
    }
}

extension VaultItem {
    /// 파일 키가 있는 항목. SSH 위임은 이 항목에만 뜻이 있다.
    public var hasFileKey: Bool {
        fields.contains(where: \.isFile)
    }

    /// 판정에 쓰는 그 어댑터의 위임. 정해 둔 것이 없으면 기본(읽기만)이다.
    public func delegation(for adapter: AdapterKind) -> Delegation {
        delegations[adapter] ?? .default
    }
}

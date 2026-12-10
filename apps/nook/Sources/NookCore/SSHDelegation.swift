import Foundation

/// 파일 키(PEM) 항목의 SSH 위임 (ADR-0053 「결정과 근거」 SSH 위임, #1483). 사람이 등록 화면에서 체크로 정한다.
///
/// 조회 · 터널링은 선언이다. 원격에서 무엇을 실행하는지는 Nook 이 강제할 수 없고, 사람이 「AI 가 이 서버를 조회해도 된다」고 맡긴다.
/// 쓰기는 긴급일 때만 사람이 켠다. 켜는 순간 지문을 받고 30분 뒤 저절로 꺼진다. 쓰기 실행은 승인 윈도우 없이 매번 지문을 받는다.
public struct SSHDelegation: Equatable, Codable {
    /// AI 가 이 키로 조회 · 터널링을 실행해도 된다. 꺼져 있으면 nook run 을 거부한다.
    public var read: Bool
    /// 쓰기 위임이 끝나는 시각. nil 이거나 지났으면 nook run --write 를 거부한다.
    public var writeUntil: Date?

    public init(read: Bool, writeUntil: Date? = nil) {
        self.read = read
        self.writeUntil = writeUntil
    }

    /// 위임을 정한 적이 없는 파일 키 항목(#1483 이전 금고 포함)은 조회만 맡긴다.
    public static let `default` = SSHDelegation(read: true)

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

    /// 사람이 지문을 확인한 순간 부른다. 그 시각부터 30분이다.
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

    /// 판정에 쓰는 위임. 정해 둔 것이 없으면 기본(조회만)이다.
    public var delegation: SSHDelegation {
        sshDelegation ?? .default
    }
}

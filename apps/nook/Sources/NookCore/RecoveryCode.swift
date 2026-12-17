import Foundation
import Security

/// 복구 코드 (ADR-0053 「도메인」 복구 코드). 앱이 만든 무작위 160비트이고, 마스터 키를 감싼 두 번째 사본을 연다.
/// base32(RFC 4648) 32글자를 4글자씩 하이픈으로 묶어 보인다. 이 표기를 복사해 보관하고, 같은 원문만 받는다.
/// 무작위 값이라 엔트로피가 160비트이고, 사람이 고른 암호가 아니므로 느린 KDF(PBKDF2 · scrypt)로 추측을 늦출
/// 이유가 없다. 감싸는 키는 HKDF-SHA256 한 번으로 만든다(KeySlots).
public struct RecoveryCode: Equatable {
    public static let byteCount = 20
    public static let groupLength = 4
    static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    public enum Failure: Error, Equatable {
        case malformed
    }

    let bytes: Data

    public init(bytes: Data) throws {
        guard bytes.count == Self.byteCount else { throw Failure.malformed }
        self.bytes = bytes
    }

    public static func generate(random: (Int) throws -> Data = SecureRandom.bytes) throws -> RecoveryCode {
        try RecoveryCode(bytes: try random(byteCount))
    }

    /// 「복사」로 보관한 원문을 읽는다. 보이는 표기(grouped)와 완전히 같아야 하고, 대소문자 · 하이픈 · 공백을 고쳐 읽지 않는다.
    public init(parsing text: String) throws {
        var bytes = Data()
        var buffer: UInt32 = 0
        var bits = 0
        for symbol in text where symbol != "-" {
            guard let index = Self.alphabet.firstIndex(of: symbol) else { throw Failure.malformed }
            buffer = buffer << 5 | UInt32(index)
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8((buffer >> UInt32(bits)) & 0xff))
            }
        }
        try self.init(bytes: bytes)
        // 글자 비교는 모양이 같은 다른 코드포인트를 같다고 보므로 바이트로 비교한다.
        guard Array(grouped.utf8) == Array(text.utf8) else { throw Failure.malformed }
    }

    /// 보이는 표기. 예: `ABCD-EFGH-…` (4글자 8묶음)
    public var grouped: String {
        var symbols: [Character] = []
        var buffer: UInt32 = 0
        var bits = 0
        for byte in bytes {
            buffer = buffer << 8 | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                symbols.append(Self.alphabet[Int((buffer >> UInt32(bits)) & 0x1f)])
            }
        }
        return stride(from: 0, to: symbols.count, by: Self.groupLength)
            .map { String(symbols[$0..<min($0 + Self.groupLength, symbols.count)]) }
            .joined(separator: "-")
    }
}

extension RecoveryCode: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "RecoveryCode(<masked>)" }

    public var debugDescription: String { description }

    public var customMirror: Mirror { Mirror(self, children: ["bytes": "<masked>"]) }
}

/// 운영체제 난수(SecRandomCopyBytes).
public enum SecureRandom {
    public enum Failure: Error, Equatable {
        case unavailable(Int32)
    }

    public static func bytes(_ count: Int) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        guard status == errSecSuccess else { throw Failure.unavailable(status) }
        return data
    }
}

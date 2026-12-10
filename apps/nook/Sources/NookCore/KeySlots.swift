import CryptoKit
import Foundation

/// 금고 머리의 감싼 마스터 키 자리 둘 (ADR-0053 「결정과 근거」 마스터 키를 보안 칩 키와 복구 코드로만 감싼다).
///
/// - 보안 칩 자리(종류 1): 보안 칩 키 표현 | 임시 공개 키(X9.63) | 봉인한 마스터 키.
///   임시 키와 보안 칩 공개 키의 ECDH 공유 비밀 → HKDF-SHA256(솔트 = 임시 공개 키) → AES-GCM.
///   감쌀 때는 보안 칩 공개 키만 쓰므로 지문을 묻지 않고, 풀 때 보안 칩 키를 써서 지문을 묻는다.
/// - 복구 코드 자리(종류 2): 솔트 16 | 봉인한 마스터 키. 복구 코드 → HKDF-SHA256(솔트) → AES-GCM.
///
/// 자리 안의 필드는 (길이 UInt32 BE | 바이트) 를 잇는다. 봉인은 자리 종류를 추가 인증 데이터로 건다.
public enum KeySlots {
    public static let enclaveKind: UInt8 = 1
    public static let recoveryKind: UInt8 = 2
    static let saltByteCount = 16

    public enum Failure: Error, Equatable {
        /// 머리에 그 종류의 자리가 없다.
        case missingSlot
        /// 자리의 바이트 배치가 맞지 않는다.
        case malformedSlot
        /// 복구 코드가 이 금고의 코드가 아니다.
        case wrongRecoveryCode
    }

    /// 처음 설정: 마스터 키를 보안 칩 키와 복구 코드로 감싼 머리.
    public static func header(masterKey: SymmetricKey, enclaveKey: EnclaveKey, recoveryCode: RecoveryCode,
                              random: (Int) throws -> Data = SecureRandom.bytes) throws -> VaultHeader {
        VaultHeader(wrappedKeys: [
            try sealForEnclave(masterKey, enclaveKey: enclaveKey),
            try sealForRecovery(masterKey, code: recoveryCode, random: random),
        ])
    }

    /// 지문 변경 · 새 기기: 보안 칩 자리만 새 키로 바꾸고 복구 코드 자리는 그대로 둔다. 종이에 적은 코드가 계속 유효하다.
    public static func replacingEnclave(_ header: VaultHeader, masterKey: SymmetricKey, enclaveKey: EnclaveKey) throws -> VaultHeader {
        guard header.wrappedKeys.contains(where: { $0.kind == recoveryKind }) else { throw Failure.missingSlot }
        let others = header.wrappedKeys.filter { $0.kind != enclaveKind }
        return VaultHeader(formatVersion: header.formatVersion,
                           wrappedKeys: [try sealForEnclave(masterKey, enclaveKey: enclaveKey)] + others)
    }

    public static func openEnclave(_ header: VaultHeader, store: EnclaveKeyStore, reason: String? = nil) throws -> SymmetricKey {
        let fields = try slotFields(header, kind: enclaveKind, count: 3)
        let ephemeral: P256.KeyAgreement.PublicKey
        do {
            ephemeral = try P256.KeyAgreement.PublicKey(x963Representation: fields[1])
        } catch {
            throw Failure.malformedSlot
        }
        let secret = try store.sharedSecret(keyData: fields[0], with: ephemeral, reason: reason)
        let wrapping = enclaveWrappingKey(secret, ephemeral: fields[1])
        do {
            return try unseal(fields[2], using: wrapping, kind: enclaveKind)
        } catch {
            throw VaultFile.Failure.unreadable
        }
    }

    public static func openRecovery(_ header: VaultHeader, code: RecoveryCode) throws -> SymmetricKey {
        let fields = try slotFields(header, kind: recoveryKind, count: 2)
        guard fields[0].count == saltByteCount else { throw Failure.malformedSlot }
        do {
            return try unseal(fields[1], using: recoveryWrappingKey(code, salt: fields[0]), kind: recoveryKind)
        } catch {
            throw Failure.wrongRecoveryCode
        }
    }

    static func sealForEnclave(_ masterKey: SymmetricKey, enclaveKey: EnclaveKey) throws -> VaultHeader.WrappedKey {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let ephemeralPublic = ephemeral.publicKey.x963Representation
        let secret = try ephemeral.sharedSecretFromKeyAgreement(with: enclaveKey.publicKey)
        let sealed = try seal(masterKey, using: enclaveWrappingKey(secret, ephemeral: ephemeralPublic), kind: enclaveKind)
        return .init(kind: enclaveKind, data: encode([enclaveKey.keyData, ephemeralPublic, sealed]))
    }

    static func sealForRecovery(_ masterKey: SymmetricKey, code: RecoveryCode,
                                random: (Int) throws -> Data) throws -> VaultHeader.WrappedKey {
        let salt = try random(saltByteCount)
        let sealed = try seal(masterKey, using: recoveryWrappingKey(code, salt: salt), kind: recoveryKind)
        return .init(kind: recoveryKind, data: encode([salt, sealed]))
    }

    private static func enclaveWrappingKey(_ secret: SharedSecret, ephemeral: Data) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeral,
                                       sharedInfo: Data("nook enclave slot v1".utf8), outputByteCount: 32)
    }

    private static func recoveryWrappingKey(_ code: RecoveryCode, salt: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: code.bytes), salt: salt,
                               info: Data("nook recovery slot v1".utf8), outputByteCount: 32)
    }

    private static func seal(_ masterKey: SymmetricKey, using wrapping: SymmetricKey, kind: UInt8) throws -> Data {
        let plain = masterKey.withUnsafeBytes { Data($0) }
        guard let combined = try AES.GCM.seal(plain, using: wrapping, authenticating: Data([kind])).combined else {
            throw Failure.malformedSlot
        }
        return combined
    }

    private static func unseal(_ sealed: Data, using wrapping: SymmetricKey, kind: UInt8) throws -> SymmetricKey {
        let plain = try AES.GCM.open(try AES.GCM.SealedBox(combined: sealed), using: wrapping, authenticating: Data([kind]))
        return SymmetricKey(data: plain)
    }

    private static func slotFields(_ header: VaultHeader, kind: UInt8, count: Int) throws -> [Data] {
        guard let slot = header.wrappedKeys.first(where: { $0.kind == kind }) else { throw Failure.missingSlot }
        let fields = try decode(slot.data)
        guard fields.count == count else { throw Failure.malformedSlot }
        return fields
    }

    static func encode(_ fields: [Data]) -> Data {
        var data = Data()
        for field in fields {
            let length = UInt32(field.count)
            data.append(contentsOf: [24, 16, 8, 0].map { UInt8((length >> $0) & 0xff) })
            data.append(field)
        }
        return data
    }

    static func decode(_ data: Data) throws -> [Data] {
        let bytes = [UInt8](data)
        var cursor = 0
        var fields: [Data] = []
        while cursor < bytes.count {
            guard bytes.count - cursor >= 4 else { throw Failure.malformedSlot }
            let length = Int(bytes[cursor..<cursor + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            cursor += 4
            guard bytes.count - cursor >= length else { throw Failure.malformedSlot }
            fields.append(Data(bytes[cursor..<cursor + length]))
            cursor += length
        }
        return fields
    }
}

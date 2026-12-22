import CryptoKit
import Foundation

/// 금고 머리의 감싼 마스터 키 자리 둘 (ADR-0053 「결정과 근거」 마스터 키를 보안 칩 키와 복구 코드로만 감싼다).
///
/// - 보안 칩 자리(종류 1 = 인증 방식을 고르기 전 금고(Touch ID 만), 3 = Touch ID 또는 Mac 암호, 4 = 사람이 고른 Touch ID 만, ADR-0061): 보안 칩 키 표현 | 임시 공개 키(X9.63) | 봉인한 마스터 키.
///   임시 키와 보안 칩 공개 키의 ECDH 공유 비밀 → HKDF-SHA256(솔트 = 임시 공개 키) → AES-GCM.
///   감쌀 때는 보안 칩 공개 키만 쓰므로 지문을 묻지 않고, 풀 때 보안 칩 키를 써서 지문을 묻는다.
/// - 복구 코드 자리(종류 2): 솔트 16 | 봉인한 마스터 키. 복구 코드 → HKDF-SHA256(솔트) → AES-GCM.
///
/// 자리 안의 필드는 (길이 UInt32 BE | 바이트) 를 잇는다. 봉인은 자리 종류를 추가 인증 데이터로 건다.
public enum KeySlots {
    /// 인증 방식을 고르기 전(ADR-0053)의 보안 칩 자리. 키는 Touch ID 만으로 쓰이고, 열린 뒤 기본 방식으로 옮긴다 (ADR-0061).
    public static let enclaveKind: UInt8 = 1
    public static let recoveryKind: UInt8 = 2
    /// Touch ID 또는 Mac 암호로 여는 보안 칩 자리. 모든 금고의 기본이다 (ADR-0061).
    public static let enclaveOrPasswordKind: UInt8 = 3
    /// 사람이 「Touch ID 만으로 열기」를 고른 보안 칩 자리 (ADR-0061). 이전 금고(종류 1)와 나눠야 옮기지 않는다.
    public static let enclaveTouchIDOnlyKind: UInt8 = 4
    static let enclaveKinds: Set<UInt8> = [enclaveKind, enclaveOrPasswordKind, enclaveTouchIDOnlyKind]

    static func kind(for policy: UnlockPolicy) -> UInt8 {
        switch policy {
        case .touchIDOnly: return enclaveTouchIDOnlyKind
        case .touchIDOrPassword: return enclaveOrPasswordKind
        }
    }

    private static func enclaveSlotKind(_ header: VaultHeader) throws -> UInt8 {
        guard let slot = header.wrappedKeys.first(where: { enclaveKinds.contains($0.kind) }) else { throw Failure.missingSlot }
        return slot.kind
    }

    /// 머리의 보안 칩 키가 받는 인증 방식. 자리가 없으면 missingSlot. 이전 금고(종류 1)의 키는 Touch ID 만으로 쓰인다.
    public static func policy(of header: VaultHeader) throws -> UnlockPolicy {
        try enclaveSlotKind(header) == enclaveOrPasswordKind ? .touchIDOrPassword : .touchIDOnly
    }

    /// 사람이 고른 인증 방식. 이전 금고는 고른 적이 없어 기본이다. 다시 감쌀 때 이 방식으로 감싼다.
    public static func chosenPolicy(of header: VaultHeader) throws -> UnlockPolicy {
        try enclaveSlotKind(header) == enclaveTouchIDOnlyKind ? .touchIDOnly : .touchIDOrPassword
    }

    /// 인증 방식을 고르기 전 금고다. 열린 뒤 기본 방식으로 옮긴다.
    public static func isLegacy(_ header: VaultHeader) throws -> Bool { try enclaveSlotKind(header) == enclaveKind }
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
    public static func header(masterKey: SymmetricKey, enclaveKey: EnclaveKey, policy: UnlockPolicy = .default,
                              recoveryCode: RecoveryCode,
                              random: (Int) throws -> Data = SecureRandom.bytes) throws -> VaultHeader {
        VaultHeader(wrappedKeys: [
            try sealForEnclave(masterKey, enclaveKey: enclaveKey, kind: kind(for: policy)),
            try sealForRecovery(masterKey, code: recoveryCode, random: random),
        ])
    }

    /// 지문 변경 · 새 기기 · 인증 방식 바꾸기: 보안 칩 자리만 새 키로 바꾸고 복구 코드 자리는 그대로 둔다. 보관한 코드가 계속 유효하다.
    public static func replacingEnclave(_ header: VaultHeader, masterKey: SymmetricKey, enclaveKey: EnclaveKey,
                                        policy: UnlockPolicy) throws -> VaultHeader {
        guard header.wrappedKeys.contains(where: { $0.kind == recoveryKind }) else { throw Failure.missingSlot }
        let others = header.wrappedKeys.filter { !enclaveKinds.contains($0.kind) }
        return VaultHeader(formatVersion: header.formatVersion,
                           wrappedKeys: [try sealForEnclave(masterKey, enclaveKey: enclaveKey, kind: kind(for: policy))] + others)
    }

    public static func openEnclave(_ header: VaultHeader, store: EnclaveKeyStore, reason: String? = nil) throws -> SymmetricKey {
        let policy = try policy(of: header)
        let kind = try enclaveSlotKind(header)
        let fields = try slotFields(header, kind: kind, count: 3)
        let ephemeral: P256.KeyAgreement.PublicKey
        do {
            ephemeral = try P256.KeyAgreement.PublicKey(x963Representation: fields[1])
        } catch {
            throw Failure.malformedSlot
        }
        let secret = try store.sharedSecret(keyData: fields[0], with: ephemeral, policy: policy, reason: reason)
        let wrapping = enclaveWrappingKey(secret, ephemeral: fields[1])
        do {
            return try unseal(fields[2], using: wrapping, kind: kind)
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

    static func sealForEnclave(_ masterKey: SymmetricKey, enclaveKey: EnclaveKey, kind: UInt8) throws -> VaultHeader.WrappedKey {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let ephemeralPublic = ephemeral.publicKey.x963Representation
        let secret = try ephemeral.sharedSecretFromKeyAgreement(with: enclaveKey.publicKey)
        let sealed = try seal(masterKey, using: enclaveWrappingKey(secret, ephemeral: ephemeralPublic), kind: kind)
        return .init(kind: kind, data: encode([enclaveKey.keyData, ephemeralPublic, sealed]))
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

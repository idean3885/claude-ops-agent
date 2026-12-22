import CryptoKit
import XCTest
@testable import NookCore

/// 감싼 마스터 키 자리 (ADR-0053 「결정과 근거」 마스터 키를 보안 칩 키와 복구 코드로만 감싼다).
final class KeySlotsTests: XCTestCase {
    private let masterKey = SymmetricKey(size: .bits256)

    private func bytes(_ key: SymmetricKey) -> Data { key.withUnsafeBytes { Data($0) } }

    // 처음 설정한 머리는 보안 칩 자리와 복구 코드 자리를 하나씩 갖고, 둘 다 같은 마스터 키를 연다.
    func test_마스터_키는_보안_칩_키와_복구_코드_각각으로_풀린다() throws {
        let enclave = FakeEnclave()
        let code = try RecoveryCode.generate()
        let header = try KeySlots.header(masterKey: masterKey, enclaveKey: try enclave.makeKey(), recoveryCode: code)
        XCTAssertEqual(header.wrappedKeys.map(\.kind), [KeySlots.enclaveOrPasswordKind, KeySlots.recoveryKind])
        XCTAssertEqual(bytes(try KeySlots.openEnclave(header, store: enclave)), bytes(masterKey))
        XCTAssertEqual(bytes(try KeySlots.openRecovery(header, code: code)), bytes(masterKey))
    }

    // 금고 파일에는 마스터 키가 감싼 형태로만 있어야 한다. 머리 바이트에 키 원문이 보이면 보안 칩 · 코드 없이 열린다.
    func test_머리에는_마스터_키_원문이_없다() throws {
        let header = try KeySlots.header(masterKey: masterKey, enclaveKey: try FakeEnclave().makeKey(),
                                         recoveryCode: try RecoveryCode.generate())
        XCTAssertNil(header.encoded().range(of: bytes(masterKey)))
    }

    // 다른 코드로는 열리지 않아야 백업 사본이 유출돼도 금고가 열리지 않는다.
    func test_틀린_복구_코드로는_풀리지_않는다() throws {
        let header = try KeySlots.header(masterKey: masterKey, enclaveKey: try FakeEnclave().makeKey(),
                                         recoveryCode: try RecoveryCode.generate())
        XCTAssertThrowsError(try KeySlots.openRecovery(header, code: try RecoveryCode.generate())) {
            XCTAssertEqual($0 as? KeySlots.Failure, .wrongRecoveryCode)
        }
    }

    // 다른 기기의 보안 칩(이 키를 모르는 칩)으로는 풀리지 않는다.
    func test_다른_보안_칩으로는_풀리지_않는다() throws {
        let header = try KeySlots.header(masterKey: masterKey, enclaveKey: try FakeEnclave().makeKey(),
                                         recoveryCode: try RecoveryCode.generate())
        XCTAssertThrowsError(try KeySlots.openEnclave(header, store: FakeEnclave())) {
            XCTAssertEqual($0 as? EnclaveFailure, .invalidated)
        }
    }

    // 머리 자리는 직렬화한 뒤 다시 읽어도 같은 키를 연다. 다음 실행은 파일에서 읽은 머리로 연다.
    func test_머리_자리는_파일에_썼다_읽어도_같은_키를_연다() throws {
        let enclave = FakeEnclave()
        let code = try RecoveryCode.generate()
        let header = try KeySlots.header(masterKey: masterKey, enclaveKey: try enclave.makeKey(), recoveryCode: code)
        let sealed = try VaultFile.seal(.empty, header: header, key: masterKey)
        let read = try VaultHeader.split(sealed).header
        XCTAssertEqual(read, header)
        XCTAssertEqual(bytes(try KeySlots.openEnclave(read, store: enclave)), bytes(masterKey))
        XCTAssertEqual(bytes(try KeySlots.openRecovery(read, code: code)), bytes(masterKey))
    }

    // 잘리거나 모양이 틀린 자리는 오류로 끝나야 한다(잘못된 길이로 읽어 넘치지 않는다).
    func test_잘린_자리는_모양_오류다() throws {
        let code = try RecoveryCode.generate()
        let header = try KeySlots.header(masterKey: masterKey, enclaveKey: try FakeEnclave().makeKey(), recoveryCode: code)
        let recovery = header.wrappedKeys[1]
        let cut = VaultHeader(wrappedKeys: [.init(kind: recovery.kind, data: recovery.data.dropLast(3))])
        XCTAssertThrowsError(try KeySlots.openRecovery(cut, code: code)) { XCTAssertEqual($0 as? KeySlots.Failure, .malformedSlot) }
        XCTAssertThrowsError(try KeySlots.openRecovery(VaultHeader(), code: code)) { XCTAssertEqual($0 as? KeySlots.Failure, .missingSlot) }
    }

    // 보안 칩 자리를 새 키로 바꿔도 복구 코드 자리는 그대로여서 보관한 코드가 계속 맞는다.
    func test_보안_칩_자리를_바꿔도_복구_코드_자리는_그대로다() throws {
        let code = try RecoveryCode.generate()
        let header = try KeySlots.header(masterKey: masterKey, enclaveKey: try FakeEnclave().makeKey(), recoveryCode: code)
        let next = FakeEnclave()
        let replaced = try KeySlots.replacingEnclave(header, masterKey: masterKey, enclaveKey: try next.makeKey(), policy: .default)
        XCTAssertEqual(replaced.wrappedKeys.filter { $0.kind == KeySlots.recoveryKind }, header.wrappedKeys.filter { $0.kind == KeySlots.recoveryKind })
        XCTAssertEqual(replaced.wrappedKeys.filter { KeySlots.enclaveKinds.contains($0.kind) }.count, 1)
        XCTAssertEqual(bytes(try KeySlots.openEnclave(replaced, store: next)), bytes(masterKey))
        XCTAssertEqual(bytes(try KeySlots.openRecovery(replaced, code: code)), bytes(masterKey))
    }

    // 상황: 인증 방식을 고르기 전(ADR-0053)에 만든 금고(보안 칩 자리 종류 1)를 새 앱이 연다.
    // 기대: 키가 Touch ID 만으로 만들어져 있어 그 방식으로 묻는다. 사람이 고른 방식은 기본이고, 옮길 대상으로 표시된다 (ADR-0061).
    func test_이전_금고는_Touch_ID_만으로_열고_고른_방식은_기본으로_읽는다() throws {
        let enclave = FakeEnclave()
        let header = try legacyHeader(enclave)
        XCTAssertEqual(try KeySlots.policy(of: header), .touchIDOnly)
        XCTAssertEqual(try KeySlots.chosenPolicy(of: header), .touchIDOrPassword)
        XCTAssertTrue(try KeySlots.isLegacy(header))
        XCTAssertEqual(bytes(try KeySlots.openEnclave(header, store: enclave)), bytes(masterKey))
        XCTAssertEqual(enclave.asked, [.touchIDOnly])
    }

    // 사람이 고른 Touch ID 만은 이전 금고와 다른 종류로 남아, 옮기기 대상이 되지 않는다.
    func test_사람이_고른_Touch_ID_만은_이전_금고와_구분된다() throws {
        let enclave = FakeEnclave()
        let header = try KeySlots.header(masterKey: masterKey, enclaveKey: try enclave.makeKey(policy: .touchIDOnly), policy: .touchIDOnly,
                                         recoveryCode: try RecoveryCode.generate())
        XCTAssertEqual(header.wrappedKeys.first?.kind, KeySlots.enclaveTouchIDOnlyKind)
        XCTAssertEqual(try KeySlots.chosenPolicy(of: header), .touchIDOnly)
        XCTAssertFalse(try KeySlots.isLegacy(header))
    }

    /// 인증 방식을 고르기 전 앱이 쓰던 머리: 보안 칩 자리 종류 1(Touch ID 만 키) + 복구 코드 자리.
    func legacyHeader(_ enclave: FakeEnclave, code: RecoveryCode? = nil) throws -> VaultHeader {
        VaultHeader(wrappedKeys: [
            try KeySlots.sealForEnclave(masterKey, enclaveKey: try enclave.makeKey(policy: .touchIDOnly), kind: KeySlots.enclaveKind),
            try KeySlots.sealForRecovery(masterKey, code: try code ?? RecoveryCode.generate(), random: SecureRandom.bytes),
        ])
    }
}

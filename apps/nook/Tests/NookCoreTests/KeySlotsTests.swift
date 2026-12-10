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
        XCTAssertEqual(header.wrappedKeys.map(\.kind), [KeySlots.enclaveKind, KeySlots.recoveryKind])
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

    // 보안 칩 자리를 새 키로 바꿔도 복구 코드 자리는 그대로여서 종이에 적은 코드가 계속 맞는다.
    func test_보안_칩_자리를_바꿔도_복구_코드_자리는_그대로다() throws {
        let code = try RecoveryCode.generate()
        let header = try KeySlots.header(masterKey: masterKey, enclaveKey: try FakeEnclave().makeKey(), recoveryCode: code)
        let next = FakeEnclave()
        let replaced = try KeySlots.replacingEnclave(header, masterKey: masterKey, enclaveKey: try next.makeKey())
        XCTAssertEqual(replaced.wrappedKeys.filter { $0.kind == KeySlots.recoveryKind }, header.wrappedKeys.filter { $0.kind == KeySlots.recoveryKind })
        XCTAssertEqual(replaced.wrappedKeys.filter { $0.kind == KeySlots.enclaveKind }.count, 1)
        XCTAssertEqual(bytes(try KeySlots.openEnclave(replaced, store: next)), bytes(masterKey))
        XCTAssertEqual(bytes(try KeySlots.openRecovery(replaced, code: code)), bytes(masterKey))
    }
}

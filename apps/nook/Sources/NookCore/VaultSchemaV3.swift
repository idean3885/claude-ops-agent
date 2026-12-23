import CryptoKit
import Foundation

/// 스키마 버전 2 · 3 의 금고 본문 (docs/design/migrations/vault-v4.md, #1571). 읽을 때 지금 스키마로 변환한다.
/// 이전에 저장된 금고 · 백업을 읽는 모양이라 고치지 않는다. 지금 스키마에서 이름이 바뀐 타입만 여기 따로 두고 나머지는 그대로 쓴다.
///
/// 파일은 처음 저장할 때까지 이전 버전으로 남아 열 때마다 다시 변환한다. 새로 만드는 id 는 매번 같아야 한다(#1509).
enum VaultSchemaV3 {
    static let versions = 2...3

    struct Contents: Decodable {
        let items: [Item]
        let values: [Value]
        let pending: [Pending]
        let registeredPrograms: [Program]?

        func migrated() -> VaultContents {
            var contents = VaultContents(items: items.map(\.migrated), values: values.map(\.migrated),
                                         registeredPrograms: (registeredPrograms ?? []).map(\.migrated))
            contents.fillMissingValueNames()
            for proposed in pending { contents.keepPending(proposed.value, of: proposed.valueID) }
            return contents
        }
    }

    struct Item: Decodable {
        let id: UUID
        let environment: String
        let name: String
        let destination: VaultItem.Destination
        let fields: [VaultItem.Field]
        let inputOrder: [VaultItem.InputStep]
        let memo: String?
        let delegations: [AdapterKind: Delegation]?
        let authScheme: AuthScheme?
        let adapter: AdapterKind?
        let tunnel: VaultItem.Tunnel?
        let inPasswordsApp: Bool?
        let deletedAt: Date?

        var migrated: VaultItem {
            var item = VaultItem(id: id, environment: environment, name: name, destination: destination, fields: fields, inputOrder: inputOrder,
                                 memo: memo, delegations: delegations ?? [:], authScheme: authScheme, adapter: adapter, tunnel: tunnel,
                                 inPasswordsApp: inPasswordsApp ?? false)
            item.deletionRequestedAt = deletedAt
            return item
        }
    }

    /// 버전 2 의 값에는 이름이 없다.
    struct Value: Decodable {
        let id: UUID
        let name: String?
        let kind: VaultValue.Kind
        let value: String
        let isSecret: Bool
        let fileName: String?

        var migrated: VaultValue {
            VaultValue(id: id, name: name ?? "", kind: kind, content: value, isSecret: isSecret, fileName: fileName)
        }
    }

    /// 회전 보류: 이전 버전의 팝오버 회전이 저장하지 않고 남긴 새 값.
    struct Pending: Decodable {
        let valueID: UUID
        let value: String
    }

    struct Program: Decodable {
        let kind: AdapterKind
        let displayName: String
        let pin: ExecutablePin
        let actions: [RegisteredAction]

        var migrated: AdapterRegistration {
            AdapterRegistration(id: kind, displayName: displayName, pin: pin, actions: actions)
        }
    }
}

extension VaultContents {
    static let pendingFieldSuffix = " (보류된 새 값)"

    /// 이전 스키마의 회전 보류를 그 값을 쓰는 항목의 새 필드로 남긴다. 목적지에서 이미 그 값으로 바꿨을 수 있어 버리지 않는다.
    /// 쓰는 항목이 여럿이면 삭제 예정이 아닌 첫 항목 하나에만 둔다. 저장된 값과 같으면 남길 것이 없다.
    /// 입력 순서에는 넣지 않는다. 넣으면 「입력」이 다음 입력란에 이 값을 친다.
    mutating func keepPending(_ content: String, of valueID: UUID) {
        guard let stored = value(id: valueID), stored.content != content else { return }
        let users = items.indices.filter { index in items[index].fields.contains { $0.valueID == valueID } }
        guard let index = users.first(where: { items[$0].deletionRequestedAt == nil }) ?? users.first,
              let origin = items[index].fields.first(where: { $0.valueID == valueID }) else { return }
        let taken = Set(items[index].fields.map(\.name))
        var name = origin.name + Self.pendingFieldSuffix
        while taken.contains(name) { name += "*" }
        let kept = VaultValue(id: Self.pendingValueID(valueID), name: name, kind: .text, content: content, isSecret: true)
        items[index].fields.append(VaultItem.Field(name: name, purpose: Self.pendingPurpose(for: origin.purpose, in: items[index]), valueID: kept.id))
        values.append(kept)
    }

    /// 화면에서 가리는 용도 중, 항목 종류와 인증 방식을 바꾸지 않는 것. 인증 방식이 쓰는 용도가 둘이 되면 그 항목의 저장과 요청이 거부된다.
    private static func pendingPurpose(for origin: Purpose, in item: VaultItem) -> Purpose {
        let purposes = item.fields.map(\.purpose)
        let masked = ([origin] + [.password, .appKey, .secret]).filter { $0.hidesValue && $0 != .fileKey }
        let accepted = masked.filter { (try? item.authScheme?.validate(purposes: purposes + [$0])) != nil || item.authScheme == nil }
        return accepted.first { CredentialKind.of(purposes: Set(purposes + [$0])) == item.credentialKind } ?? accepted.first ?? .password
    }

    private static func pendingValueID(_ valueID: UUID) -> UUID {
        UUID(uuid: Array(SHA256.hash(data: Data("pending/\(valueID.uuidString)".utf8))).withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) })
    }
}

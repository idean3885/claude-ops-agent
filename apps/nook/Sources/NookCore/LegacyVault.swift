import CryptoKit
import Foundation

/// 형식 1 금고 본문 (#1485 이전): 필드가 값을 직접 가졌다. 읽을 때 지금 형식(값 참조 · 값 이름)으로 옮긴다.
///
/// 옮기는 규칙:
/// - 필드 값마다 단독 값을 하나씩 만든다. 같은 내용의 값도 합치지 않는다. 합칠지는 사람이 참조 제안에서 Touch ID 로 정한다.
/// - 값 id 는 항목 id 와 필드 이름으로 정한다(#1509). 파일은 처음 저장할 때까지 형식 1 로 남아 열 때마다 다시 옮긴다.
///   무작위로 만들면 편집 화면을 연 때와 저장하는 때의 id 가 달라, 값을 그대로 둔 저장이 「값 없음」으로 거부된다.
/// - 값 이름은 필드 이름이다(#1507). 한 항목의 필드 이름은 겹치지 않아 한 항목 안의 값 이름도 겹치지 않는다.
/// - 용도는 종류 · 비밀 여부 · 이름에서 보수적으로 고른다(Purpose.inferred).
/// - SSH 위임(sshDelegation)은 SSH 어댑터의 위임이 된다.
/// - 회전 보류(항목 · 칸 이름)는 그 칸이 가리키게 된 값의 보류가 된다. 칸이 없으면 버린다(형식 1 저장도 그때 지웠다).
/// - 환경 변수 이름 · 허용 명령은 마지막 수단 `nook run` 이 쓰므로 그대로 옮긴다.
enum LegacyVault {
    static let formatVersion = 1

    /// 같은 항목의 같은 필드면 늘 같은 id. 한 항목의 필드 이름은 겹치지 않는다.
    static func valueID(item: UUID, field: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data("\(item.uuidString)/\(field)".utf8)))
        return UUID(uuid: (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                           digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]))
    }

    struct Contents: Decodable {
        let items: [Item]
        let pending: [Pending]

        func migrated() -> VaultContents {
            var values: [VaultValue] = []
            var newPending: [PendingSecret] = []
            let migratedItems = items.map { legacy -> VaultItem in
                let fields = legacy.fields.map { field -> VaultItem.Field in
                    let value = VaultValue(id: valueID(item: legacy.id, field: field.name), name: field.name, kind: field.kind, value: field.value, isSecret: field.isSecret, fileName: field.fileName)
                    values.append(value)
                    return VaultItem.Field(name: field.name,
                                           purpose: Purpose.inferred(kind: field.kind, isSecret: field.isSecret, name: field.name),
                                           valueID: value.id, environmentName: field.environmentName)
                }
                for proposed in pending where proposed.itemID == legacy.id {
                    guard let index = legacy.fields.firstIndex(where: { $0.name == proposed.fieldName }) else { continue }
                    newPending.append(PendingSecret(valueID: fields[index].valueID, value: proposed.value))
                }
                return VaultItem(id: legacy.id, environment: legacy.environment, name: legacy.name,
                                 destination: legacy.destination, fields: fields, inputOrder: legacy.inputOrder,
                                 allowedCommands: legacy.allowedCommands ?? [], memo: legacy.memo,
                                 delegations: legacy.sshDelegation.map { [.ssh: $0] } ?? [:])
            }
            return VaultContents(items: migratedItems, values: values, pending: newPending)
        }
    }

    /// #1468 이전에는 허용 목록, #1472 이전에는 메모, #1483 이전에는 SSH 위임이 없다.
    struct Item: Decodable {
        let id: UUID
        let environment: String
        let name: String
        let destination: VaultItem.Destination
        let fields: [Field]
        let inputOrder: [VaultItem.InputStep]
        let allowedCommands: [AllowedCommand]?
        let memo: String?
        let sshDelegation: Delegation?
    }

    /// #1468 이전에는 환경 변수 이름, #1479 이전에는 종류 · 파일 이름이 없다. 종류가 없으면 텍스트다.
    struct Field: Decodable {
        let name: String
        let value: String
        let isSecret: Bool
        let environmentName: String?
        let kind: VaultValue.Kind
        let fileName: String?

        enum CodingKeys: String, CodingKey {
            case name, value, isSecret, environmentName, kind, fileName
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            value = try container.decode(String.self, forKey: .value)
            isSecret = try container.decode(Bool.self, forKey: .isSecret)
            environmentName = try container.decodeIfPresent(String.self, forKey: .environmentName)
            kind = try container.decodeIfPresent(VaultValue.Kind.self, forKey: .kind) ?? .text
            fileName = try container.decodeIfPresent(String.self, forKey: .fileName)
        }
    }

    struct Pending: Decodable {
        let itemID: UUID
        let fieldName: String
        let value: String
    }
}

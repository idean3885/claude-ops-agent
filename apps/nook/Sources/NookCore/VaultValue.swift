import Foundation

/// 값 (ADR-0053 「도메인」 값, #1485, #1507). 금고에 저장하는 단독 단위이고 이름 · 내용 · 비밀 여부를 가진다. 필드는 id 로 값을 참조한다.
/// 참조가 1개 이상일 때만 존재한다. 값을 바꾸면 참조하는 모든 필드가 새 값을 쓰고, 이전 값은 남기지 않는다.
/// 이름은 필수이고 화면 · 목록에 값 대신 보인다. 같은 항목의 같은 용도 값을 이름으로 가른다.
/// 파일 키(#1479)는 내용 바이트의 base64 를 값으로 두고, 원래 파일 이름은 표시용으로만 둔다(경로는 두지 않는다).
/// 문자열 출력에는 값을 싣지 않는다.
public struct VaultValue: Equatable, Codable, Identifiable {
    public let id: UUID
    /// 값의 이름. 비어 있으면 저장하지 않는다(VaultContents.save). 형식 2 까지의 금고는 이름이 없어 읽을 때 필드 이름으로 채운다.
    public var name: String
    public var kind: Kind
    public var value: String
    public var isSecret: Bool
    /// 파일 키의 원래 파일 이름. 텍스트는 nil 이다.
    public var fileName: String?

    /// 값의 종류. 텍스트는 타이핑 · 복사 · 환경 변수 값으로 쓰고, 파일은 실행 동안만 임시 파일로 꺼내 그 경로를 쓴다.
    public enum Kind: String, Codable {
        case text
        case file
    }

    public init(id: UUID = UUID(), name: String = "", kind: Kind, value: String, isSecret: Bool, fileName: String? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.value = value
        self.isSecret = isSecret
        self.fileName = fileName
    }

    /// 이름을 비워 두면 필드로 붙일 때 필드 이름이 된다(ItemDraft.addField).
    public static func text(_ value: String, isSecret: Bool, name: String = "", id: UUID = UUID()) -> VaultValue {
        VaultValue(id: id, name: name, kind: .text, value: value, isSecret: isSecret)
    }

    /// 파일 키 값. 파일 키는 늘 비밀이다.
    public static func file(contents: Data, fileName: String, name: String = "", id: UUID = UUID()) -> VaultValue {
        VaultValue(id: id, name: name, kind: .file, value: contents.base64EncodedString(), isSecret: true, fileName: fileName)
    }

    enum CodingKeys: String, CodingKey {
        case id, name, kind, value, isSecret, fileName
    }

    /// 형식 2 까지의 값에는 이름 키가 없다. 빈 이름으로 읽고 금고 본문이 필드 이름으로 채운다(VaultContents.fillMissingValueNames).
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        kind = try container.decode(Kind.self, forKey: .kind)
        value = try container.decode(String.self, forKey: .value)
        isSecret = try container.decode(Bool.self, forKey: .isSecret)
        fileName = try container.decodeIfPresent(String.self, forKey: .fileName)
    }

    /// 이름이 있다(앞뒤 공백을 뺀 글자가 있다).
    public var hasName: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    public var isFile: Bool { kind == .file }

    /// 파일 키의 내용 바이트. 텍스트면 nil 이다.
    public var fileContents: Data? {
        isFile ? Data(base64Encoded: value) : nil
    }

    /// 같은 값인가. 종류와 내용만 본다. 참조로 바꿀 후보를 찾는 데 쓴다.
    func hasSameValue(as other: VaultValue) -> Bool {
        kind == other.kind && value == other.value
    }
}

/// 필드와 그 필드가 참조하는 값. 타이핑 · 실행처럼 값이 필요한 자리만 금고 본문(VaultContents.resolvedFields)에서 받아 쓴다.
public struct ResolvedField: Equatable {
    public let field: VaultItem.Field
    public let stored: VaultValue

    public var name: String { field.name }
    public var purpose: Purpose { field.purpose }
    public var environmentName: String? { field.environmentName }
    public var effectiveEnvironmentName: String? { field.effectiveEnvironmentName }
    public var isFile: Bool { stored.isFile }
    public var isSecret: Bool { stored.isSecret }
    public var value: String { stored.value }
    public var fileContents: Data? { stored.fileContents }
    public var fileName: String? { stored.fileName }
}

/// 저장할 항목과 이번에 새로 넣거나 바꾸는 값 (#1485). 참조만 하는 기존 값은 values 에 넣지 않는다.
/// values 에 기존 값과 같은 id 를 넣으면 그 값을 바꾸는 것이고, 그 값을 참조하는 모든 필드가 새 값을 쓴다.
public struct ItemDraft: Equatable {
    public var item: VaultItem
    public var values: [VaultValue]

    public init(item: VaultItem, values: [VaultValue] = []) {
        self.item = item
        self.values = values
    }

    /// 새 단독 값을 만들어 필드로 붙인다. 값에 이름이 없으면 필드 이름을 값 이름으로 쓴다.
    public mutating func addField(_ name: String, purpose: Purpose, value: VaultValue, environmentName: String? = nil) {
        var value = value
        if !value.hasName { value.name = name }
        values.append(value)
        item.fields.append(VaultItem.Field(name: name, purpose: purpose, valueID: value.id, environmentName: environmentName))
    }

    /// 금고에 있는 값을 참조하는 필드를 붙인다. 값을 복사하지 않는다.
    public mutating func addReference(_ name: String, purpose: Purpose, valueID: UUID, environmentName: String? = nil) {
        item.fields.append(VaultItem.Field(name: name, purpose: purpose, valueID: valueID, environmentName: environmentName))
    }
}

/// 「참조로 바꿀까요」 후보 (ADR-0053 「흐름」 값 참조). 저장할 필드의 값이 금고의 다른 값과 같다.
/// 화면이 묻고 Touch ID 를 받은 뒤에만 VaultContents.useReference 로 바꾼다. 값은 담지 않는다.
public struct ReferenceCandidate: Equatable {
    public let fieldName: String
    /// 참조로 바꿀 금고의 기존 값.
    public let valueID: UUID
    /// 그 값을 쓰는 항목.
    public let usedBy: [UUID]
}

private let masked = "<masked>"

extension VaultValue: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "VaultValue(id: \(id), name: \(name), kind: \(kind.rawValue), value: \(masked), isSecret: \(isSecret))" }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["id": id, "name": name, "kind": kind.rawValue, "value": masked, "isSecret": isSecret])
    }
}

extension ResolvedField: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "ResolvedField(\(field.description), \(stored.description))" }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["field": field.description, "stored": stored.description])
    }
}

extension ItemDraft: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "ItemDraft(item: \(item.description), values: \(values.map(\.description)))" }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["item": item.description, "values": values.map(\.description)])
    }
}

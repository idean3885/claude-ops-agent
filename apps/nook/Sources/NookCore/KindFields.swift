import Foundation

/// 종류마다 정해진 필드 (#1558). 새 항목은 종류를 고르면 이 필드가 이 순서로 나오고 사람은 값만 넣거나 기존 값에 연결한다.
/// 기본 제공이고 화면에서 고치지 않는다. 순서는 입력하는 순서이기도 하다.
public struct KindField: Equatable {
    public let name: String
    public let purpose: Purpose

    public init(_ name: String, _ purpose: Purpose) {
        self.name = name
        self.purpose = purpose
    }
}

extension KindField {
    /// 로그인하는 곳의 URL (#1564). 메모 대신 금고 목록에 보이는 안내 값이다. 비워도 되고, 「입력」이 치지 않는다(VaultItem.deliveryOrder).
    public static let loginURL = KindField("URL", .address)
}

extension CredentialKind {
    /// 새 항목 화면에 보이는 순서.
    public static let choices: [CredentialKind] = [.login, .ssh, .api, .general]

    public var fields: [KindField] {
        switch self {
        case .login: return [KindField("계정", .account), KindField("암호", .password), .loginURL]
        case .ssh: return [KindField("주소", .address), KindField("계정", .account), KindField("파일 키", .fileKey)]
        case .api: return [KindField("주소", .address), KindField("앱키", .appKey), KindField("시크릿", .secret)]
        case .general: return [KindField("", .general)]
        }
    }

    /// 저장하려면 채워야 하는 것. 비운 필드는 저장하지 않으므로, 이것이 없으면 다른 종류가 된다.
    public var required: String {
        switch self {
        case .login: return "계정이나 암호를 넣어 주세요."
        case .ssh: return "파일 키를 넣어 주세요."
        case .api: return "앱키나 시크릿을 넣어 주세요."
        case .general: return "값을 넣어 주세요."
        }
    }
}

/// 새 항목의 필드가 연결할 수 있는 기존 값 하나 (#1558). 「항목 › 필드」와 용도뿐이고 값 내용은 없다.
public struct ValueLink: Identifiable, Equatable {
    public var id: UUID { valueID }
    public let valueID: UUID
    /// 그 값을 가리키는 첫 「항목 › 필드」.
    public let path: String
    public let purpose: Purpose
    public let isFile: Bool
}

extension VaultContents {
    /// 연결할 수 있는 값. 값마다 하나이고 삭제 예정 항목의 필드는 뺀다.
    public var valueLinks: [ValueLink] {
        var seen: Set<UUID> = []
        return visibleItems.filter { $0.deletionRequestedAt == nil }.flatMap { item in
            item.fields.compactMap { field in
                guard let stored = value(id: field.valueID), seen.insert(stored.id).inserted else { return nil }
                return ValueLink(valueID: stored.id, path: ValuePath.of(item, field: field.name), purpose: field.purpose, isFile: stored.isFile)
            }
        }
    }
}

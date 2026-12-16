import Foundation

/// 용도 다시 맞추기 (#1507). 이전 금고 · 키체인에서 옮긴 필드는 용도가 보수적으로(Purpose.inferred) 암호 · 일반으로 들어가
/// 앱키 · 시크릿 필드가 있어도 API 자격 증명으로 판정되지 않는다. 필드 이름으로 용도 후보를 계산하고,
/// 사람이 후보를 보고 승인(Touch ID)할 때만 바꾼다. 저절로 바꾸지 않는다: 이름만으로 고른 용도가 틀리면 인증 방식이 엉뚱한 값을 대상에 넣는다.
public enum PurposeGuess {
    /// 필드 이름에서 고른 용도. 맞는 규칙이 없으면 nil 이다. 파일 키는 고르지 않는다(파일은 파일을 고른 필드만).
    /// 이름은 소문자로 바꾸고 공백 · 하이픈 · 밑줄 · 점을 뗀 뒤 위에서부터 먼저 맞는 규칙을 쓴다.
    /// 시크릿을 앞에 두어 AWS_SECRET_ACCESS_KEY 처럼 시크릿과 키 이름이 함께 든 이름은 시크릿이 된다.
    public static func purpose(forFieldName name: String) -> Purpose? {
        let key = normalized(name)
        guard !key.isEmpty else { return nil }
        for rule in rules where rule.matches(key) { return rule.purpose }
        return nil
    }

    static func normalized(_ name: String) -> String {
        String(name.lowercased().filter { !" -_.".contains($0) })
    }

    private struct Rule {
        let purpose: Purpose
        /// 이름 어디에 들어 있어도 맞는 낱말.
        let contained: [String]
        /// 이름 전체가 같아야 맞는 낱말. 짧아서 다른 낱말 안에 흔히 들어가는 것(id · user 등)이다.
        let exact: [String]

        func matches(_ key: String) -> Bool {
            exact.contains(key) || contained.contains { key.contains($0) }
        }
    }

    private static let rules: [Rule] = [
        Rule(purpose: .secret, contained: ["secret", "시크릿"], exact: []),
        Rule(purpose: .password, contained: ["password", "passwd", "비밀번호"], exact: ["pw", "암호"]),
        Rule(purpose: .appKey, contained: ["appkey", "accesskey", "앱키"], exact: []),
        Rule(purpose: .secret, contained: ["token", "apikey", "토큰"], exact: []),
        Rule(purpose: .account, contained: ["username", "userid"], exact: ["user", "id", "login", "account", "계정", "아이디"]),
        Rule(purpose: .address, contained: ["url", "endpoint", "host", "address"], exact: ["주소"]),
    ]
}

/// 용도를 바꿀 후보 한 줄: 항목 · 필드 이름 · 지금 용도 → 제안 용도. 값은 담지 않는다.
public struct PurposeChange: Equatable, Identifiable {
    public let itemID: UUID
    public let fieldName: String
    public let current: Purpose
    public let suggested: Purpose

    public var id: String { "\(itemID.uuidString)/\(fieldName)" }
}

extension VaultContents {
    /// 용도를 바꿀 후보: 보이는 항목(삭제 예정 제외)의 용도가 암호 · 일반인 텍스트 필드 중, 필드 이름이 다른 용도를 가리키는 것.
    /// 금고를 바꾸지 않는다.
    public var purposeChanges: [PurposeChange] {
        visibleItems.flatMap { item in
            item.fields.compactMap { field -> PurposeChange? in
                guard [.password, .general].contains(field.purpose), !field.isFile,
                      let suggested = PurposeGuess.purpose(forFieldName: field.name), suggested != field.purpose else { return nil }
                return PurposeChange(itemID: item.id, fieldName: field.name, current: field.purpose, suggested: suggested)
            }
        }
    }

    /// 고른 후보를 한 번에 바꾼다. approve(Touch ID)가 거절이면 아무것도 바꾸지 않고 false 다.
    /// 후보를 계산한 뒤 그 필드의 용도가 달라졌으면(다른 화면에서 바꿈) 그 줄은 건너뛴다. 항목 검사(인증 방식 등)에 걸리면 하나도 바꾸지 않는다.
    @discardableResult
    public mutating func applyPurposeChanges(_ chosen: [PurposeChange], approve: () -> Bool) throws -> Bool {
        guard !chosen.isEmpty, approve() else { return false }
        var next = self
        for (itemID, changes) in Dictionary(grouping: chosen, by: \.itemID) {
            guard var item = next.item(id: itemID) else { continue }
            for change in changes {
                guard let index = item.fields.firstIndex(where: { $0.name == change.fieldName && $0.purpose == change.current }) else { continue }
                item.fields[index].purpose = change.suggested
            }
            try next.save(item)
        }
        self = next
        return true
    }
}

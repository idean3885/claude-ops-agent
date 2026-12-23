import Foundation

/// 「암호 앱에도 있음」 항목을 저장한 뒤의 안내 (#1509). 시스템 암호 앱의 내용은 읽지도 쓰지도 못해, 사람이 옮기도록 알리기만 한다.
/// 문구에는 항목 · 필드 이름만 싣고 값은 싣지 않는다.
public struct PasswordsAppNotice: Equatable {
    public let title: String
    public let detail: String

    /// 저장 전후의 금고 본문을 비교한다. 같은 값을 가리키는 다른 항목도 본다. 알릴 것이 없으면 nil 이다.
    public static func make(before: VaultContents, after: VaultContents) -> PasswordsAppNotice? {
        var added: [String] = []
        var changed: [String] = []
        for item in after.visibleItems where item.inPasswordsApp {
            guard let old = before.item(id: item.id), old.inPasswordsApp else {
                added.append(item.reference)
                continue
            }
            let oldValues = Set(old.fields.filter(\.isLogin).compactMap { before.value(id: $0.valueID)?.content })
            changed += item.fields
                .filter { field in field.isLogin && after.value(id: field.valueID).map { !oldValues.contains($0.content) } == true }
                .map { ValuePath.of(item, field: $0.name) }
        }
        if !changed.isEmpty {
            let more = added.isEmpty ? "" : "\n\n새로 표시한 항목도 암호 앱에 넣어 주세요: \(added.joined(separator: ", "))"
            return PasswordsAppNotice(title: "암호 앱도 고쳐 주세요.",
                                      detail: "바뀐 필드: \(changed.joined(separator: ", "))\n조회 화면의 「복사」로 새 값을 옮깁니다." + more)
        }
        guard !added.isEmpty else { return nil }
        return PasswordsAppNotice(title: "암호 앱에도 넣어 주세요.",
                                  detail: "\(added.joined(separator: ", "))\n암호 앱에서 새 항목을 만들고 웹사이트 · 계정 · 암호를 넣습니다. 값은 조회 화면의 「복사」로 옮깁니다. 이미 있으면 그대로 둡니다.")
    }
}

extension VaultItem.Field {
    /// 시스템 암호 앱에 옮기는 필드: 계정 · 암호.
    var isLogin: Bool { purpose == .account || purpose == .password }
}

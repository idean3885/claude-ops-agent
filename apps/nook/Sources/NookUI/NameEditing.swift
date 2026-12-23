import Combine
import Foundation

/// 목록에서 이름을 바로 고치는 상태 (#1571). 이름을 두 번 누르면 입력란이 된다. 저장은 Return 만이고, Esc 나 다른 곳 누르기는 취소다.
/// 이전 이름을 남기지 않아 실수로 저장하면 롤백할 수 없다.
public final class NameEditing: ObservableObject {
    @Published public private(set) var id: UUID?
    @Published public var text = ""
    private var original = ""
    /// 지금 이름을 읽는다. 목록에 보이는 「환경 · 이름」이 아니라 이름만이다.
    public var name: ((UUID) -> String?)?
    public var save: ((UUID, String) -> Void)?

    public init() {}

    public func begin(_ id: UUID) {
        guard let name = name?(id) else { return }
        original = name
        text = name
        self.id = id
    }

    /// 저장하고 끝낸다. 비웠거나 그대로면 저장하지 않는다. 저장하지 못하면 부른 쪽이 이유를 알리고 이름은 이전 그대로다.
    public func commit() {
        guard let id else { return }
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = nil
        guard !name.isEmpty, name != original else { return }
        save?(id, name)
    }

    /// Esc · 다른 곳 누르기. 고치는 중이었으면 true 다.
    @discardableResult
    public func cancel() -> Bool {
        guard id != nil else { return false }
        id = nil
        return true
    }
}

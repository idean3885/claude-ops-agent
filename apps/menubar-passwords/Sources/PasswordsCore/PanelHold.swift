import Foundation

/// 팝오버 버튼이 키체인을 쓰는 동안 팝오버를 닫지 않게 붙잡는다 (#1424).
/// 키체인 암호 대화상자는 macOS 의 다른 프로세스가 띄워, 뜨는 순간 팝오버가 포커스를 잃고
/// 대화상자 클릭도 바깥 클릭으로 잡힌다. 붙잡은 동안 들어온 닫기 요청은 무시하고,
/// 마지막으로 놓을 때 팝오버를 다시 앞으로 가져와야 하는지 알려 준다.
public struct PanelHold {
    public private(set) var depth = 0

    public init() {}

    /// 붙잡은 동안에는 닫지 않는다.
    public var allowsClose: Bool { depth == 0 }

    public mutating func begin() { depth += 1 }

    /// 놓는다. 마지막으로 놓았으면 true 를 돌려준다(팝오버를 다시 앞으로 가져올 때).
    @discardableResult
    public mutating func end() -> Bool {
        guard depth > 0 else { return false }
        depth -= 1
        return depth == 0
    }
}

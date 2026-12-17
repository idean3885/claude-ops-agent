import Foundation

/// 상단 바 아이콘을 눌렀을 때 팝오버를 열지 닫을지 정한다 (#1488). 팝오버는 셸의 것과 모듈의 것이 한 자리를 나눠 쓴다.
/// 팝오버는 바깥 클릭을 보고 스스로 닫히는데, 아이콘도 그 바깥이라 아이콘을 누르는 순간 먼저 닫힌다.
/// 그 클릭을 「닫혀 있으니 연다」로 읽으면 아이콘으로는 닫을 수 없다.
public struct PanelToggle {
    public enum Owner: Equatable {
        case shell
        case module(Module)
    }

    public enum Click: Equatable {
        case open
        case close(Owner)
        /// 이 클릭이 이미 닫았다.
        case ignore
    }

    /// 누르기 전 이만큼 안에 닫혔으면 이 클릭이 닫은 것으로 본다(초). 누른 순간을 모르고 뗀 순간만 알 때를 위한 여유다.
    static let closedByClick: TimeInterval = 0.3

    public private(set) var owner: Owner?
    private var closedAt: TimeInterval?

    public init() {}

    /// 시각은 모두 시스템 가동 시간(NSEvent.timestamp 와 같은 기준)이다. 누른 순간과 비교하므로 오래 눌렀다 떼도 같다.
    public func click(pressedAt: TimeInterval) -> Click {
        if let owner { return .close(owner) }
        if let closedAt, closedAt >= pressedAt - Self.closedByClick { return .ignore }
        return .open
    }

    public mutating func opened(_ owner: Owner) { self.owner = owner }

    /// 지금 떠 있는 쪽이 닫혔을 때만 받는다. 탭을 바꾸면 이전 쪽의 닫힘 신호가 새 팝오버가 뜬 뒤에 올 수 있다.
    public mutating func closed(_ owner: Owner, at time: TimeInterval) {
        guard self.owner == owner else { return }
        self.owner = nil
        closedAt = time
    }
}

public extension PanelTab {
    /// 아이콘을 눌렀을 때 열 탭. 마지막에 쓴 탭이고, 그 모듈이 없으면 첫 모듈, 설치된 모듈이 없으면 홈이다.
    static func initial(saved: [String: String], installed: [Module]) -> PanelTab {
        guard let first = installed.first else { return .home }
        switch PanelTab(saved) {
        case .home: return .home
        case .module(let module) where installed.contains(module): return .module(module)
        default: return .module(first)
        }
    }
}

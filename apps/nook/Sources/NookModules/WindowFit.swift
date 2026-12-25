import Foundation

/// 내용 크기가 바뀔 때 윈도우 프레임을 맞추는 계산. 위쪽 끝을 고정하고 아래로만 늘이거나 줄인다 (#1472).
/// 화면 좌표는 아래가 원점이라 위쪽 끝은 maxY 다.
public enum WindowFit {
    /// - current: 지금 윈도우 프레임
    /// - chrome: 프레임과 내용 영역의 크기 차(제목 막대 등)
    /// - content: 뷰가 알린 새 내용 크기
    /// - visible: 상단 바 · Dock 을 뺀 화면. 내용이 이보다 길면 화면 높이까지만 늘이고, 아래로 넘치면 위로 옮긴다.
    /// - returns: 새 프레임. 내용 크기가 0 이하이거나 바뀐 것이 없으면 nil(그대로 둔다).
    public static func topAnchored(current: CGRect, chrome: CGSize, content: CGSize, visible: CGRect? = nil) -> CGRect? {
        guard content.width > 0, content.height > 0 else { return nil }
        let height = min(content.height + chrome.height, visible?.height ?? .infinity)
        let size = CGSize(width: content.width + chrome.width, height: height)
        guard abs(size.width - current.width) > 0.5 || abs(size.height - current.height) > 0.5 else { return nil }
        return CGRect(x: current.minX, y: max(current.maxY - size.height, visible?.minY ?? -.infinity), width: size.width, height: size.height)
    }

    /// 크기를 조절할 수 있는 윈도우의 새 프레임. 왼쪽 위를 고정하고, 최소보다 작거나 화면보다 큰 크기는 맞춘다. 아래로 넘치면 위로 옮긴다.
    public static func resized(_ current: CGRect, to size: CGSize, minimum: CGSize, visible: CGRect?) -> CGRect {
        let limit = visible?.size ?? size
        let width = max(min(size.width, limit.width), minimum.width), height = max(min(size.height, limit.height), minimum.height)
        return CGRect(x: current.minX, y: max(current.maxY - height, visible?.minY ?? -.infinity), width: width, height: height)
    }

    /// 쓰고 있는 화면으로 옮길 자리. 이미 그 화면에 있으면 nil 이라 사람이 옮겨 둔 자리를 지킨다. 다른 화면이면 그 화면 가운데다.
    /// - screen: 쓰고 있는 화면 전체
    /// - visible: 그 화면에서 상단 바 · Dock 을 뺀 자리
    public static func origin(of window: CGRect, on screen: CGRect, visible: CGRect) -> CGPoint? {
        guard !screen.contains(CGPoint(x: window.midX, y: window.midY)) else { return nil }
        return CGPoint(x: max(visible.minX, visible.midX - window.width / 2), y: max(visible.minY, visible.midY - window.height / 2))
    }
}

/// 사람이 조절한 윈도우 크기를 기억한다 (#1571). 기억한 것이 없거나 읽지 못하면 기본 크기다.
public struct RememberedSize {
    private let key: String
    private let standard: CGSize
    private let defaults: UserDefaults

    public init(key: String, standard: CGSize, defaults: UserDefaults = .standard) {
        self.key = key
        self.standard = standard
        self.defaults = defaults
    }

    public var value: CGSize { remembered ?? standard }

    /// 사람이 조절한 적이 없으면 nil 이다.
    public var remembered: CGSize? {
        guard let size = defaults.string(forKey: key).map(NSSizeFromString), size.width > 0, size.height > 0 else { return nil }
        return size
    }

    public func remember(_ size: CGSize) {
        defaults.set(NSStringFromSize(size), forKey: key)
    }
}

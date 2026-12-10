import CoreGraphics

/// 내용 크기가 바뀔 때 윈도우 프레임을 맞추는 계산. 위쪽 끝을 고정하고 아래로만 늘이거나 줄인다 (#1472).
/// 화면 좌표는 아래가 원점이라 위쪽 끝은 maxY 다.
public enum WindowFit {
    /// - current: 지금 윈도우 프레임
    /// - chrome: 프레임과 내용 영역의 크기 차(제목 막대 등)
    /// - content: 뷰가 알린 새 내용 크기
    /// - returns: 새 프레임. 내용 크기가 0 이하이거나 바뀐 것이 없으면 nil(그대로 둔다).
    public static func topAnchored(current: CGRect, chrome: CGSize, content: CGSize) -> CGRect? {
        guard content.width > 0, content.height > 0 else { return nil }
        let size = CGSize(width: content.width + chrome.width, height: content.height + chrome.height)
        guard abs(size.width - current.width) > 0.5 || abs(size.height - current.height) > 0.5 else { return nil }
        return CGRect(x: current.minX, y: current.maxY - size.height, width: size.width, height: size.height)
    }
}

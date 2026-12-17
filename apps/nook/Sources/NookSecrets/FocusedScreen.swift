import AppKit
import NookModules

extension NSWindow {
    /// 윈도우를 띄우기 전에 부른다. 지금 쓰고 있는 화면(입력을 받는 윈도우가 있는 화면)과 데스크탑에 뜨게 한다.
    /// 윈도우를 다시 쓰므로 옮기지 않으면 지난번에 띄운 화면에 그대로 뜬다.
    func moveToFocusedScreen(_ screen: NSScreen? = NSScreen.main) {
        collectionBehavior.insert(.moveToActiveSpace)
        guard let screen, let origin = WindowFit.origin(of: frame, on: screen.frame, visible: screen.visibleFrame) else { return }
        setFrameOrigin(origin)
    }
}

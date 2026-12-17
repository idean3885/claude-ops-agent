import Foundation

/// 단축키 표시. 수식 키 순서는 macOS 메뉴와 같다(⌃ ⌥ ⇧ ⌘).
public enum HotKeyLabel {
    public static func text(control: Bool, option: Bool, shift: Bool, command: Bool, key: String) -> String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + key
    }
}

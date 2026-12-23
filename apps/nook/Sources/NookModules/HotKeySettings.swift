import Foundation

/// 사람이 바꾼 전역 단축키 (#1552). 모듈 id → 단축키로 셸의 설정 파일에 두고, 없으면 모듈의 기본 단축키를 쓴다.
/// 저장은 모듈 공통이고 모든 모듈을 앱 화면에서 바꿀 수 있다.
public struct HotKeySettings: Equatable, Codable {
    public var overrides: [String: HotKey] = [:]

    public init(overrides: [String: HotKey] = [:]) { self.overrides = overrides }

    public static func url(in support: URL = NookPaths.support) -> URL { support.appendingPathComponent("hotkeys.json") }

    /// 파일이 없거나 읽지 못하면 모두 기본값이다. 단축키가 사라져 캡처를 시작할 수 없게 되는 것보다 기본값으로 돌아가는 편이 낫다.
    public static func load(from url: URL = url()) -> HotKeySettings {
        guard let data = try? Data(contentsOf: url), let settings = try? JSONDecoder().decode(HotKeySettings.self, from: data) else {
            return HotKeySettings()
        }
        return settings
    }

    public func save(to url: URL = url()) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try AtomicFile.write(try encoder.encode(self), to: url)
    }

    public func hotKey(for module: Module) -> HotKey? { overrides[module.id] ?? module.hotKey }

    public func isCustom(_ module: Module) -> Bool { overrides[module.id] != nil }

    /// 기본값과 같으면 지운다. 기본값이 바뀌는 업데이트를 그대로 받게 한다.
    public mutating func set(_ hotKey: HotKey, for module: Module) {
        overrides[module.id] = hotKey == module.hotKey ? nil : hotKey
    }

    public mutating func reset(_ module: Module) { overrides[module.id] = nil }

    /// 바꾸지 못하는 이유. nil 이면 바꿀 수 있다.
    public enum Rejection: Equatable {
        /// 수식 키가 없거나 ⇧ 뿐인 글자 · 숫자 키. 전역 단축키로 잡으면 그 글자(⇧ 면 대문자 · 기호)를 어디서도 입력할 수 없다 (#1558).
        case needsModifier
        /// 다른 모듈의 단축키와 같다.
        case taken(by: Module)

        public var text: String {
            switch self {
            case .needsModifier: return "⌃ ⌥ ⌘ 중 하나와 함께 누르세요(F1~F20 은 혼자 써도 됩니다)"
            case .taken(let module): return "\(module.name) 의 단축키와 같습니다"
            }
        }
    }

    /// 그 모듈에 이 단축키를 줄 수 있는지 본다. 다른 앱과 겹치는지는 등록해 봐야 알므로 셸이 등록 결과로 판정한다.
    public func rejection(_ hotKey: HotKey, for module: Module, among modules: [Module] = Module.all) -> Rejection? {
        let hasModifier = hotKey.control || hotKey.option || hotKey.command
        if !hasModifier && !HotKeyNames.isFunctionKey(hotKey.keyCode) { return .needsModifier }
        if let other = modules.first(where: { $0 != module && self.hotKey(for: $0)?.sameKeys(as: hotKey) == true }) { return .taken(by: other) }
        return nil
    }
}

extension HotKey {
    /// 표시 이름은 빼고 누르는 키만 비교한다.
    public func sameKeys(as other: HotKey) -> Bool {
        keyCode == other.keyCode && control == other.control && option == other.option && shift == other.shift && command == other.command
    }
}

/// 녹화한 키의 표시 이름 (#1552). 글자 · 숫자는 키보드 배열의 글자를 쓰고, 그 밖은 이 표의 이름을 쓴다.
public enum HotKeyNames {
    /// Carbon 가상 키 코드 → F1~F20. 맥 키보드의 기본 설정에서는 fn 을 함께 눌러야 들어오므로 기본 단축키와 같이 「fn」 을 붙인다.
    static let functionKeys: [Int: String] = [
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6", 0x62: "F7", 0x64: "F8", 0x65: "F9", 0x6D: "F10",
        0x67: "F11", 0x6F: "F12", 0x69: "F13", 0x6B: "F14", 0x71: "F15", 0x6A: "F16", 0x40: "F17", 0x4F: "F18", 0x50: "F19", 0x5A: "F20",
    ]
    static let specialKeys: [Int: String] = [
        0x24: "↩", 0x30: "⇥", 0x31: "Space", 0x33: "⌫", 0x35: "⎋", 0x75: "⌦",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑", 0x73: "↖", 0x77: "↘", 0x74: "⇞", 0x79: "⇟",
    ]

    public static func isFunctionKey(_ keyCode: Int) -> Bool { functionKeys[keyCode] != nil }

    /// characters 는 수식 키를 뺀 그 키의 글자(NSEvent.charactersIgnoringModifiers)다.
    public static func name(keyCode: Int, characters: String?) -> String? {
        if let function = functionKeys[keyCode] { return "fn " + function }
        if let special = specialKeys[keyCode] { return special }
        guard let characters, let first = characters.first, !first.isWhitespace, !first.isNewline else { return nil }
        return String(first).uppercased()
    }
}

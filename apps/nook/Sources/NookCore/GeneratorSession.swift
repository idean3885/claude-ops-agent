import Foundation

/// 암호 생성기가 떠 있는 동안의 상태 (#1571). 열리자마자 만들고, 규칙을 바꾸면 다시 만든다.
/// 사이트에 넣은 것은 복사한 암호다. 복사한 뒤 다시 만들어도 마지막으로 복사한 암호와 그 규칙을 기억해, 수정 화면에는 그것을 입력한다.
/// 클립보드는 60초 뒤 지워지지만 여기에는 닫을 때까지 남는다. 문자열 출력에는 암호를 싣지 않는다.
public struct GeneratorSession: Equatable {
    public struct Made: Equatable {
        public let password: String
        public let rule: PasswordRule
    }

    public private(set) var current: Made
    public private(set) var copied: Made?

    public init(rule: PasswordRule) {
        current = Self.make(rule)
    }

    public var rule: PasswordRule { current.rule }

    /// 수정 화면에 입력할 것.
    public var entry: Made { copied ?? current }

    /// 닫기 전에 입력할지 물어야 하는가. 복사했으면 목적지를 이미 그 암호로 바꿨을 수 있다.
    public var asksBeforeClosing: Bool { copied != nil }

    /// 규칙을 바꿔 다시 만든다. 만들 수 없는 규칙이면 맞춰 고친 것을 쓴다.
    public mutating func use(_ rule: PasswordRule) { current = Self.make(rule.fitted()) }

    public mutating func regenerate() { current = Self.make(rule) }

    public mutating func markCopied() { copied = current }

    private static func make(_ rule: PasswordRule) -> Made {
        Made(password: PasswordGenerator.make(rule: rule), rule: rule)
    }
}

extension GeneratorSession: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "GeneratorSession(<masked>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["password": "<masked>"]) }
}

extension PasswordRule {
    /// 생성기에서 고를 수 있는 특수문자. 사이트가 거부하는 것을 눌러서 제외한다.
    public static let selectableSymbols = Array("!@#$%^&*()-_=+[]{};:,.?/<>~|")
    static let minimumRange = 0...9

    /// 하나만 바꾼 규칙.
    public func with(length: Int? = nil, uppercase: Int? = nil, lowercase: Int? = nil, digits: Int? = nil, minimumSymbols: Int? = nil,
                     symbols: String? = nil) -> PasswordRule {
        PasswordRule(name: name, length: length ?? self.length, minimumUppercase: uppercase ?? minimumUppercase,
                     minimumLowercase: lowercase ?? minimumLowercase, minimumDigits: digits ?? minimumDigits,
                     minimumSymbols: minimumSymbols ?? self.minimumSymbols, symbols: symbols ?? self.symbols)
    }

    /// 특수문자 하나를 넣거나 뺀다. 순서는 selectableSymbols 를 따른다.
    public func toggling(_ symbol: Character) -> PasswordRule {
        var chosen = Set(symbols)
        if chosen.remove(symbol) == nil { chosen.insert(symbol) }
        let known = Self.selectableSymbols.filter(chosen.contains)
        let next = known + symbols.filter { chosen.contains($0) && !known.contains($0) }
        return with(minimumSymbols: next.isEmpty ? 0 : max(minimumSymbols, 1), symbols: String(next))
    }

    /// 만들 수 있게 맞춘 규칙: 길이를 범위 안으로, 최소 개수의 합을 길이 안으로 줄인다. 쓸 특수문자가 없으면 최소 개수도 0 이다.
    public func fitted() -> PasswordRule {
        func clamp(_ count: Int) -> Int { min(max(count, Self.minimumRange.lowerBound), Self.minimumRange.upperBound) }
        let length = min(max(length, Self.lengthRange.lowerBound), Self.lengthRange.upperBound)
        var counts = [clamp(minimumUppercase), clamp(minimumLowercase), clamp(minimumDigits), symbols.isEmpty ? 0 : clamp(minimumSymbols)]
        while counts.reduce(0, +) > length, let most = counts.indices.max(by: { counts[$0] < counts[$1] }) { counts[most] -= 1 }
        return with(length: length, uppercase: counts[0], lowercase: counts[1], digits: counts[2], minimumSymbols: counts[3])
    }
}

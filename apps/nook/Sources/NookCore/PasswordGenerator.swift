import Foundation

/// 새 암호를 만든다 (#1422). 규칙은 `PasswordRule` 이 정하고, 규칙을 넘기지 않으면 기본 규칙이다 (#1458).
/// 기본 규칙: 16자, 대문자 · 소문자 · 숫자를 하나 이상, 특수문자를 2개 이상 넣는다. 특수문자는 `!@#%^*-_=` 에서만 고른다.
public enum PasswordGenerator {
    public static let length = PasswordRule.standard.length
    public static let uppercase = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    public static let lowercase = Array("abcdefghijklmnopqrstuvwxyz")
    public static let digits = Array("0123456789")
    public static let symbols = Array(PasswordRule.standard.symbols)
    public static let minimumSymbols = PasswordRule.standard.minimumSymbols

    /// 운영 경로. SystemRandomNumberGenerator 는 운영체제의 암호학적 난수원을 쓴다.
    public static func make(rule: PasswordRule = .standard) -> String {
        var generator = SystemRandomNumberGenerator()
        return make(rule: rule, using: &generator)
    }

    public static func make<G: RandomNumberGenerator>(using generator: inout G) -> String {
        make(rule: .standard, using: &generator)
    }

    /// 종류별 최소 개수를 먼저 채우고 나머지는 전체 집합에서 고른 뒤 섞는다.
    /// 규칙은 불러올 때 검사를 마친 것만 들어온다. 검사를 거치지 않은 규칙이면 기본 규칙으로 만든다.
    public static func make<G: RandomNumberGenerator>(rule: PasswordRule, using generator: inout G) -> String {
        let rule = (try? rule.validate()) == nil ? PasswordRule.standard : rule
        let ruleSymbols = Array(rule.symbols)
        let all = uppercase + lowercase + digits + ruleSymbols
        var characters: [Character] = []
        for _ in 0..<rule.minimumUppercase { characters.append(uppercase.randomElement(using: &generator)!) }
        for _ in 0..<rule.minimumLowercase { characters.append(lowercase.randomElement(using: &generator)!) }
        for _ in 0..<rule.minimumDigits { characters.append(digits.randomElement(using: &generator)!) }
        for _ in 0..<rule.minimumSymbols { characters.append(ruleSymbols.randomElement(using: &generator)!) }
        while characters.count < rule.length { characters.append(all.randomElement(using: &generator)!) }
        characters.shuffle(using: &generator)
        return String(characters)
    }
}

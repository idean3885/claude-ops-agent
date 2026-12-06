import Foundation

/// 회전에 쓰는 새 암호를 만든다 (#1422).
/// 16자, 대문자 · 소문자 · 숫자를 하나 이상, 특수문자를 2개 이상 넣는다. 특수문자는 `!@#%^*-_=` 에서만 고른다.
/// 길이 8~19자와 `< > & +` 금지를 요구하는 사이트에서 이 목록으로 만든 암호가 통과했다. 너무 엄격하면 받지 않는 사이트가 있어 이 정도로 둔다.
public enum PasswordGenerator {
    public static let length = 16
    public static let uppercase = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    public static let lowercase = Array("abcdefghijklmnopqrstuvwxyz")
    public static let digits = Array("0123456789")
    public static let symbols = Array("!@#%^*-_=")
    public static let minimumSymbols = 2

    /// 운영 경로. SystemRandomNumberGenerator 는 운영체제의 암호학적 난수원을 쓴다.
    public static func make() -> String {
        var generator = SystemRandomNumberGenerator()
        return make(using: &generator)
    }

    /// 종류별 최소 개수를 먼저 채우고 나머지는 전체 집합에서 고른 뒤 섞는다.
    public static func make<G: RandomNumberGenerator>(using generator: inout G) -> String {
        let all = uppercase + lowercase + digits + symbols
        var characters: [Character] = []
        characters.append(uppercase.randomElement(using: &generator)!)
        characters.append(lowercase.randomElement(using: &generator)!)
        characters.append(digits.randomElement(using: &generator)!)
        for _ in 0..<minimumSymbols { characters.append(symbols.randomElement(using: &generator)!) }
        while characters.count < length { characters.append(all.randomElement(using: &generator)!) }
        characters.shuffle(using: &generator)
        return String(characters)
    }
}

import Foundation

/// 새 암호를 만드는 규칙 (#1458). 대상 시스템마다 길이 상한 · 필수 문자 종류 · 허용 특수문자가 달라
/// 기본 규칙 하나와 사람이 더하는 프리셋을 둔다. 프리셋은 대상이 기본 규칙을 거부한 것이 확인될 때만 더한다.
/// 규칙은 값이 아니라 모양만 담는다. 파일에 두어도 자격이 새지 않는다.
public struct PasswordRule: Equatable, Hashable, Codable {
    public let name: String
    public let length: Int
    public let minimumUppercase: Int
    public let minimumLowercase: Int
    public let minimumDigits: Int
    public let minimumSymbols: Int
    /// 쓸 수 있는 특수문자. 비어 있으면 특수문자를 쓰지 않는다.
    public let symbols: String

    public init(name: String, length: Int, minimumUppercase: Int, minimumLowercase: Int,
                minimumDigits: Int, minimumSymbols: Int, symbols: String) {
        self.name = name
        self.length = length
        self.minimumUppercase = minimumUppercase
        self.minimumLowercase = minimumLowercase
        self.minimumDigits = minimumDigits
        self.minimumSymbols = minimumSymbols
        self.symbols = symbols
    }

    /// 기본 규칙. 길이 8~19자와 `< > & +` 금지를 요구하는 사이트에서 통과한 규칙이다 (#1422).
    /// 길이 16 은 흔한 길이 상한(16 · 19 · 20자) 중 가장 작은 값이다.
    public static let standard = PasswordRule(name: "기본", length: 16, minimumUppercase: 1, minimumLowercase: 1,
                                              minimumDigits: 1, minimumSymbols: 2, symbols: "!@#%^*-_=")

    public static let lengthRange = 8...64

    public enum Rejection: Error, Equatable {
        case emptyName
        case lengthOutOfRange
        case negativeMinimum
        case minimumsExceedLength
        case symbolsRequiredButNone
        /// 영문 · 숫자 · 공백 · 비 ASCII 는 특수문자 목록에 둘 수 없다.
        case invalidSymbol
        case duplicateSymbol
    }

    public func validate() throws {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { throw Rejection.emptyName }
        if !Self.lengthRange.contains(length) { throw Rejection.lengthOutOfRange }
        let minimums = [minimumUppercase, minimumLowercase, minimumDigits, minimumSymbols]
        if minimums.contains(where: { $0 < 0 }) { throw Rejection.negativeMinimum }
        if minimums.reduce(0, +) > length { throw Rejection.minimumsExceedLength }
        if minimumSymbols > 0 && symbols.isEmpty { throw Rejection.symbolsRequiredButNone }
        for character in symbols {
            guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1,
                  scalar.isASCII, scalar.value > 0x20, scalar.value < 0x7F,
                  !character.isLetter, !character.isNumber else { throw Rejection.invalidSymbol }
        }
        if Set(symbols).count != symbols.count { throw Rejection.duplicateSymbol }
    }

    /// 생성기 옆에 보이는 한 줄. 예: `16자 · 대문자 1+ · 소문자 1+ · 숫자 1+ · 특수 2+ (!@#%^*-_=)`
    public var summary: String {
        var parts = ["\(length)자"]
        if minimumUppercase > 0 { parts.append("대문자 \(minimumUppercase)+") }
        if minimumLowercase > 0 { parts.append("소문자 \(minimumLowercase)+") }
        if minimumDigits > 0 { parts.append("숫자 \(minimumDigits)+") }
        if symbols.isEmpty {
            parts.append("특수문자 없음")
        } else {
            parts.append("특수 \(minimumSymbols)+ (\(symbols))")
        }
        return parts.joined(separator: " · ")
    }
}

/// 규칙 목록. 첫 항목은 언제나 기본 규칙이고, 프리셋 파일의 규칙이 그 뒤에 온다 (#1458).
public enum PasswordRules {
    /// 프리셋 파일 자리. 사람이 대상의 거부를 확인했을 때 편집기로 더한다.
    public static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MenubarPasswords/password-rules.json")
    }

    public struct Loaded: Equatable {
        public let rules: [PasswordRule]
        /// 파일을 읽지 못했거나 규칙 일부를 버렸을 때의 안내. 파일이 없으면 nil 이다.
        public let notice: String?
    }

    /// 파일이 없으면 기본 규칙만. 형식이 틀리면 기본 규칙만 쓰고 안내를 낸다.
    /// 규칙 하나가 틀리면 그 규칙만 버린다. 이름이 기본 규칙 · 앞선 규칙과 겹치면 버린다.
    public static func load(from url: URL = fileURL) -> Loaded {
        guard let data = try? Data(contentsOf: url) else { return Loaded(rules: [.standard], notice: nil) }
        return parse(data)
    }

    public static func parse(_ data: Data) -> Loaded {
        guard let decoded = try? JSONDecoder().decode([PasswordRule].self, from: data) else {
            return Loaded(rules: [.standard], notice: "생성 규칙 파일을 읽지 못해 기본 규칙만 씀")
        }
        var rules = [PasswordRule.standard]
        var dropped = 0
        for rule in decoded {
            if (try? rule.validate()) == nil || rules.contains(where: { $0.name == rule.name }) {
                dropped += 1
                continue
            }
            rules.append(rule)
        }
        return Loaded(rules: rules, notice: dropped > 0 ? "생성 규칙 \(dropped)개를 형식이 맞지 않아 제외함" : nil)
    }
}

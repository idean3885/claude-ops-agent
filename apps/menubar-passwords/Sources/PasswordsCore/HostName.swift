import Foundation

/// 항목의 키. 정규화한 호스트 이름이다 (ADR-0051 「도메인」 정규화).
public struct HostName: Hashable, Comparable, Codable, CustomStringConvertible {
    public let value: String

    public enum Rejection: Error, Equatable {
        case empty
        case nonASCII
        case containsWhitespace
        case containsScheme
        case containsPath
        case containsPort
        case invalidLabel
    }

    /// 앞뒤 공백을 걷고, 거부 조건을 본 뒤, 소문자로 바꾸고 끝 점 하나를 뗀다.
    /// 남은 이름은 호스트 이름 규칙(RFC 1123)을 따라야 한다: 점으로 나눈 라벨마다 1~63자,
    /// 영문 소문자 · 숫자 · 하이픈만, 하이픈으로 시작하거나 끝나지 않고, 전체 253자 이하.
    public init(normalizing raw: String) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Rejection.empty }
        guard trimmed.unicodeScalars.allSatisfy({ $0.isASCII }) else { throw Rejection.nonASCII }
        guard !trimmed.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            throw Rejection.containsWhitespace
        }
        guard !trimmed.contains("://") else { throw Rejection.containsScheme }
        guard !trimmed.contains("/") else { throw Rejection.containsPath }
        guard !trimmed.contains(":") else { throw Rejection.containsPort }

        var lowered = trimmed.lowercased()
        if lowered.hasSuffix(".") { lowered.removeLast() }
        guard !lowered.isEmpty else { throw Rejection.empty }
        guard Self.isValidHostName(lowered) else { throw Rejection.invalidLabel }
        value = lowered
    }

    private static let labelCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")

    private static func isValidHostName(_ name: String) -> Bool {
        guard name.utf8.count <= 253 else { return false }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        return labels.allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63
                && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.unicodeScalars.allSatisfy { labelCharacters.contains($0) }
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        try self.init(normalizing: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }

    /// 실측 전용 예약 이름인가. RFC 2606 의 `.invalid` 최상위 도메인은 실제 호스트가 될 수 없다.
    /// 실측 하위 명령은 이 이름만 받아, 확인 없이 도는 앱 자신의 쓰기 · 지우기가 진짜 항목에 닿지 않게 한다.
    public var isMeasurementReserved: Bool { value == "invalid" || value.hasSuffix(".invalid") }

    public static func < (lhs: HostName, rhs: HostName) -> Bool { lhs.value < rhs.value }

    public var description: String { value }
}

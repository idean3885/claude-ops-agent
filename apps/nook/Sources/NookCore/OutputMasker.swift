import Foundation

/// 허용된 명령의 출력에서 칸 값을 가린다 (ADR-0053 「결정과 근거」 출력 가림, #1468).
///
/// 칸 값과 바이트가 정확히 같은 부분을 `***` 로 바꾼다. 출력은 조각으로 오므로 가장 긴 값 길이 - 1 바이트를
/// 붙잡아 두고 다음 조각과 이어 본다. 그래서 조각 경계에 걸친 값도 가려진다. 같은 자리에서 여러 값이 맞으면 긴 값을 먼저 가린다.
/// 한계: 정확히 같은 바이트만 가린다. 인코딩(base64 · URL 인코딩)하거나 쪼개 찍은 값은 가리지 못한다.
/// 4바이트 미만 값도 가리지만, 짧은 값은 출력의 다른 글자와 우연히 같아 그 글자까지 가린다.
public struct OutputMasker {
    public static let replacement = Array("***".utf8)

    private let secrets: [[UInt8]]
    private let longest: Int
    private var held: [UInt8] = []

    public init(secrets: [String]) {
        self.init(secretBytes: secrets.map { Data($0.utf8) })
    }

    /// 바이트로 받는다. 파일 키(#1479)는 UTF-8 이 아닐 수 있다.
    public init(secretBytes: [Data]) {
        let unique = Set(secretBytes.filter { !$0.isEmpty }.map { Array($0) })
        self.secrets = unique.sorted { $0.count > $1.count }
        longest = self.secrets.first?.count ?? 0
    }

    /// 조각 하나를 받아 내보낼 수 있는 만큼 가려서 돌려준다. 값의 앞부분일 수 있는 끝은 붙잡아 둔다.
    public mutating func feed(_ chunk: Data) -> Data {
        held.append(contentsOf: chunk)
        return drain(final: false)
    }

    /// 출력이 끝났다. 붙잡아 둔 바이트를 가려서 모두 내보낸다.
    public mutating func finish() -> Data {
        drain(final: true)
    }

    private mutating func drain(final: Bool) -> Data {
        var output: [UInt8] = []
        output.reserveCapacity(held.count)
        var index = 0
        while index < held.count {
            // 남은 바이트가 가장 긴 값보다 짧으면 다음 조각에서 값이 이어질 수 있다.
            if !final, held.count - index < longest { break }
            if let match = secrets.first(where: { matches($0, at: index) }) {
                output.append(contentsOf: Self.replacement)
                index += match.count
            } else {
                output.append(held[index])
                index += 1
            }
        }
        held.removeFirst(index)
        return Data(output)
    }

    private func matches(_ secret: [UInt8], at index: Int) -> Bool {
        guard held.count - index >= secret.count else { return false }
        for offset in 0..<secret.count where held[index + offset] != secret[offset] {
            return false
        }
        return true
    }
}

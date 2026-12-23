import CoreGraphics
import Foundation

/// 메뉴 막대의 Nook 아이콘 오른쪽에 보이는 항목 (#1562). 항목마다 자기 그림(MetricGlyph)이 하나 있다.
public enum Metric: String, CaseIterable, Identifiable {
    case cpu
    case memory

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "메모리"
        }
    }

    /// 항목의 그림. 앱 그림과 같은 틀(AppGlyph)이고, 한 색으로 그리는 토큰(MonoGlyphStyle)도 같이 쓴다.
    public var glyph: AppGlyph {
        switch self {
        case .cpu: return AppGlyph(line: MetricMark.chip(), dot: MetricMark.chipCore())
        case .memory: return AppGlyph(line: MetricMark.memoryStick(), dot: MetricMark.memoryCells())
        }
    }
}

/// 항목 그림의 좌표. 외부 이미지 · SF Symbols 를 쓰지 않는다. 한 변이 1 인 정사각형이고 원점은 왼쪽 아래다.
/// 두 줄로 보일 때 한 변이 10pt 안팎이라, 선은 적고 간격은 넓게 둔다.
enum MetricMark {
    /// CPU: 네모난 칩과 네 변의 다리 둘씩.
    static func chip() -> CGPath {
        let path = CGMutablePath()
        let low: CGFloat = 0.2, high: CGFloat = 0.8, leg: CGFloat = 0.14
        path.addRoundedRect(in: CGRect(x: low, y: low, width: high - low, height: high - low), cornerWidth: 0.08, cornerHeight: 0.08)
        for at in [0.38, 0.62] as [CGFloat] {
            for (from, to) in [(low, low - leg), (high, high + leg)] {
                path.move(to: CGPoint(x: at, y: from))
                path.addLine(to: CGPoint(x: at, y: to))
                path.move(to: CGPoint(x: from, y: at))
                path.addLine(to: CGPoint(x: to, y: at))
            }
        }
        return path
    }

    static func chipCore() -> CGPath {
        CGPath(rect: CGRect(x: 0.39, y: 0.39, width: 0.22, height: 0.22), transform: nil)
    }

    /// 메모리: 가로로 긴 기판과 아래쪽 다리 셋.
    static func memoryStick() -> CGPath {
        let path = CGMutablePath()
        path.addRoundedRect(in: CGRect(x: 0.06, y: 0.34, width: 0.88, height: 0.44), cornerWidth: 0.06, cornerHeight: 0.06)
        for x in [0.26, 0.5, 0.74] as [CGFloat] {
            path.move(to: CGPoint(x: x, y: 0.34))
            path.addLine(to: CGPoint(x: x, y: 0.2))
        }
        return path
    }

    static func memoryCells() -> CGPath {
        let path = CGMutablePath()
        for x in [0.24, 0.6] as [CGFloat] { path.addRect(CGRect(x: x, y: 0.47, width: 0.16, height: 0.18)) }
        return path
    }
}

/// Monitor 가 잰 점유율(%) 한 번. metrics 신호에 싣는다.
public struct MetricSample: Equatable {
    public let cpu: Double
    public let memory: Double

    public init(cpu: Double, memory: Double) {
        self.cpu = cpu
        self.memory = memory
    }

    /// 아무 프로세스나 보낼 수 있는 통로라, 점유율이 아닌 값은 메뉴 막대에 싣지 않는다.
    public init?(_ info: [String: String]) {
        func percent(_ metric: Metric) -> Double? {
            info[metric.rawValue].flatMap(Double.init).flatMap { (0...100).contains($0) ? $0 : nil }
        }
        guard let cpu = percent(.cpu), let memory = percent(.memory) else { return nil }
        self.init(cpu: cpu, memory: memory)
    }

    public var info: [String: String] { [Metric.cpu.rawValue: String(cpu), Metric.memory.rawValue: String(memory)] }

    public subscript(metric: Metric) -> Double {
        switch metric {
        case .cpu: return cpu
        case .memory: return memory
        }
    }

    /// 소수 한 자리. 100 은 자릿수가 늘지 않게 정수로 쓴다.
    public func text(_ metric: Metric) -> String {
        let value = self[metric]
        return value >= 99.95 ? "100%" : String(format: "%.1f%%", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

/// 재는 주기 (#1562). CPU 점유율은 이 시간 동안의 평균이다.
public enum MetricInterval: Int, CaseIterable, Identifiable {
    case two = 2
    case five = 5
    case ten = 10

    public static let standard = MetricInterval.five

    public var id: Int { rawValue }
    public var name: String { "\(rawValue)초" }

    /// 저장한 값. 고른 적이 없거나 목록에 없는 값이면 기본값이다.
    public init(saved: Int) { self = MetricInterval(rawValue: saved) ?? .standard }

}

/// 셸이 Monitor 를 띄울 때 넘기는 인자 (#1562).
public struct MonitorArguments: Equatable {
    public let interval: MetricInterval
    /// 띄운 셸의 프로세스 번호. Monitor 는 이 프로세스가 끝나면 함께 끝난다. 없으면 사람이 앱을 직접 연 것이다.
    public let shell: pid_t?

    public init(interval: MetricInterval, shell: pid_t) {
        self.interval = interval
        self.shell = shell
    }

    public init(_ arguments: [String]) {
        func number(_ name: String) -> Int32? {
            arguments.firstIndex(of: name).flatMap { arguments.dropFirst($0 + 1).first }.flatMap { Int32($0) }
        }
        interval = MetricInterval(saved: Int(number("--interval") ?? 0))
        shell = number("--shell").flatMap { $0 > 1 ? $0 : nil }
    }

    /// Monitor 가 상태 신호에 싣는 자기 번호. 셸은 이것으로 Monitor 가 끝나는 것을 지켜본다.
    public static func signed(_ info: [String: String]) -> [String: String] {
        info.merging(["pid": String(ProcessInfo.processInfo.processIdentifier)]) { $1 }
    }

    public static func sender(_ info: [String: String]) -> pid_t? { info["pid"].flatMap { pid_t($0) } }

    public var list: [String] { ["--interval", String(interval.rawValue)] + (shell.map { ["--shell", String($0)] } ?? []) }
}

/// 메뉴 막대에 보일 항목의 선택 (#1562). 항목마다 따로 켜고 끈다. 고른 적이 없으면 모두 켜져 있다.
public struct MetricSelection: Equatable {
    public private(set) var shown: Set<Metric>

    public init(_ shown: Set<Metric> = Set(Metric.allCases)) { self.shown = shown }

    /// 저장한 값. nil 은 고른 적이 없음이고, 빈 목록은 모두 끔이다.
    public init(saved: [String]?) { self.init(saved.map { Set($0.compactMap(Metric.init)) } ?? Set(Metric.allCases)) }

    public var saved: [String] { ordered.map(\.rawValue) }

    /// 화면에 보이는 순서.
    public var ordered: [Metric] { Metric.allCases.filter(shown.contains) }

    /// 재야 하는가. 메뉴 막대에도 Monitor 화면에도 보일 값이 없으면 Monitor 를 띄워 두지 않는다.
    public func needsMeasuring(pageOpen: Bool) -> Bool { !shown.isEmpty || pageOpen }

    public mutating func toggle(_ metric: Metric) {
        if shown.remove(metric) == nil { shown.insert(metric) }
    }
}

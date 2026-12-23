import Dispatch
import Foundation
import NookModules

/// CPU · 메모리 점유율을 재서 셸에 알린다 (#1562). 화면은 없다. 메뉴 막대와 앱 화면은 셸이 그린다.
/// 셸이 띄우고 셸이 끝나면 함께 끝난다. AppKit 을 싣지 않는다: 실으면 쓰지 않는 화면 코드가 메모리의 대부분을 차지한다.
public final class MonitorApp {
    /// 첫 값까지의 시간(초). CPU 는 두 시점의 차이라 바로 낼 수 없다. 주기가 길어도 이보다 오래 기다리게 하지 않는다.
    private static let firstDelay: TimeInterval = 2
    private let arguments: MonitorArguments
    private var timer: Timer?
    private var shell: DispatchSourceProcess?
    private var ticks: [UInt32]?
    private var last: MetricSample?
    private var failed = false
    private var signals: [AnyObject] = []
    /// 화면이 없는 앱은 App Nap 으로 타이머가 늦어진다.
    private let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "점유율 측정")

    public init(_ arguments: MonitorArguments) { self.arguments = arguments }

    public func run() -> Never {
        endWithShell()
        signals = [ModuleSignal.report.observe(.monitor) { [weak self] _ in self?.report() }]
        ticks = SystemUsage.cpuTicks()
        let period = TimeInterval(arguments.interval.rawValue)
        let timer = Timer(fire: Date().addingTimeInterval(Self.firstDelay), interval: period, repeats: true) { [weak self] _ in self?.measure() }
        // 다른 앱의 타이머와 묶어 깨어나는 횟수를 줄인다.
        timer.tolerance = period / 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        reportStatus()
        while true { RunLoop.main.run() }
    }

    /// 셸이 강제로 끝나도 남지 않는다. 셸 없이 사람이 앱을 직접 열었으면 보일 자리가 없어 바로 끝난다.
    private func endWithShell() {
        guard let pid = arguments.shell else { exit(0) }
        shell = ProcessExit.watch(pid) { exit(0) }
    }

    private func measure() {
        let now = SystemUsage.cpuTicks()
        let cpu = ticks.flatMap { old in now.flatMap { CPULoad.percent(from: old, to: $0) } }
        ticks = now
        let sample = cpu.flatMap { cpu in SystemUsage.memoryPercent().map { MetricSample(cpu: cpu, memory: $0) } }
        let wasFailed = failed
        failed = sample == nil
        last = sample
        if let sample { ModuleSignal.metrics.post(.monitor, sample.info) }
        if failed != wasFailed { reportStatus() }
    }

    private func report() {
        reportStatus()
        if let last { ModuleSignal.metrics.post(.monitor, last.info) }
    }

    private func reportStatus() {
        let status = failed
            ? ModuleStatus(level: .attention, text: "점유율을 읽지 못했습니다", version: RunningApp.version)
            : ModuleStatus(level: .ok, text: "\(arguments.interval.name)마다 측정", version: RunningApp.version)
        ModuleSignal.status.post(.monitor, MonitorArguments.signed(status.info))
    }
}

import Darwin
import Foundation

/// CPU 점유율 계산 (#1562). 커널은 시작한 뒤 쌓인 틱만 주므로 두 번 읽은 차이로 구한다.
public enum CPULoad {
    /// 틱은 user · system · idle · nice 순서다(CPU_STATE_*). 32비트 카운터라 넘치면 0 부터 다시 세므로 넘침을 감안해 뺀다.
    /// 그사이 흐른 틱이 없으면 nil 이다.
    public static func percent(from old: [UInt32], to new: [UInt32]) -> Double? {
        guard old.count == 4, new.count == 4 else { return nil }
        let spent = zip(new, old).map { Double($0 &- $1) }
        let total = spent.reduce(0, +)
        return total > 0 ? (total - spent[Int(CPU_STATE_IDLE)]) / total * 100 : nil
    }
}

/// 메모리 점유율 계산 (#1562). 앱 메모리(언제든 비울 수 있는 것 제외) · 고정 · 압축 메모리의 합이다.
/// 파일 캐시는 필요하면 바로 비워지므로 넣지 않는다.
public struct MemoryPages {
    let anonymous, purgeable, wired, compressed: UInt64

    public init(anonymous: UInt64, purgeable: UInt64, wired: UInt64, compressed: UInt64) {
        self.anonymous = anonymous
        self.purgeable = purgeable
        self.wired = wired
        self.compressed = compressed
    }

    public func percent(pageSize: UInt64, total: UInt64) -> Double? {
        guard total > 0 else { return nil }
        let app = anonymous > purgeable ? anonymous - purgeable : 0
        return min(100, Double((app + wired + compressed) * pageSize) / Double(total) * 100)
    }
}

/// 커널에서 읽는 자리. 권한이 필요 없는 공개 API 만 쓴다.
enum SystemUsage {
    /// 부를 때마다 포트 참조가 늘어 한 번만 받는다.
    private static let host = mach_host_self()

    static func cpuTicks() -> [UInt32]? {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        let ticks = load.cpu_ticks
        return result == KERN_SUCCESS ? [ticks.0, ticks.1, ticks.2, ticks.3] : nil
    }

    static func memoryPercent() -> Double? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        return MemoryPages(anonymous: UInt64(stats.internal_page_count), purgeable: UInt64(stats.purgeable_count),
                           wired: UInt64(stats.wire_count), compressed: UInt64(stats.compressor_page_count))
            .percent(pageSize: UInt64(vm_kernel_page_size), total: ProcessInfo.processInfo.physicalMemory)
    }
}

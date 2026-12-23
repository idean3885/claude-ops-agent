import AppKit
import NookModules
import XCTest
@testable import NookUI

/// 메뉴 막대의 Nook 표식과 항목 (#1562).
final class StatusIconTests: XCTestCase {
    private let sample = MetricSample(cpu: 15.4, memory: 79.7)

    func test_켠_항목이_없거나_잰_값이_없으면_표식만_보인다() {
        XCTAssertEqual(StatusIcon.make().size.width, MenuBarLook.mark)
        XCTAssertEqual(StatusIcon.make(sample, showing: []).size.width, MenuBarLook.mark)
        XCTAssertEqual(StatusIcon.make(nil, showing: [.cpu]).size.width, MenuBarLook.mark)
    }

    // 값이 바뀔 때 폭이 달라지면 메뉴 막대의 옆 아이콘이 갱신할 때마다 밀린다.
    func test_값이_바뀌어도_폭은_그대로다() {
        for metrics in [[Metric.cpu], [.cpu, .memory]] {
            let widths = [0, 9.9, 15.4, 100].map { StatusIcon.make(MetricSample(cpu: $0, memory: $0), showing: metrics).size.width }
            XCTAssertEqual(Set(widths).count, 1)
        }
    }

    // 두 줄로 작아져도 줄마다 자기 아이콘이 있다. 두 줄의 아이콘 자리가 비어 있지 않고 서로 다르다.
    func test_두_줄이면_줄마다_자기_아이콘이_있다() throws {
        let bitmap = try draw(StatusIcon.make(MetricSample(cpu: 50, memory: 50), showing: [.cpu, .memory]))
        let left = Int(MenuBarLook.mark + MenuBarLook.gap) * scale, side = Int(MenuBarLook.stacked.icon) * scale
        func row(_ top: Int) -> [Bool] {
            (0..<(bitmap.pixelsHigh / 2)).flatMap { y in (0..<side).map { (bitmap.colorAt(x: left + $0, y: top + y)?.alphaComponent ?? 0) > 0.5 } }
        }
        let cpu = row(0), memory = row(bitmap.pixelsHigh / 2)
        XCTAssertTrue(cpu.contains(true) && memory.contains(true))
        XCTAssertNotEqual(cpu, memory)
    }

    // 상황: 항목을 하나만 켰다.
    // 기대: 두 줄일 때보다 크게, 세로 가운데 한 줄로 보인다. 두 줄용 작은 배치로 그려도 값은 맞아 다른 신호가 없다.
    func test_하나면_가운데_한_줄로_크게_보인다() throws {
        let both = StatusIcon.make(sample, showing: [.cpu, .memory])
        for metric in Metric.allCases {
            let one = StatusIcon.make(sample, showing: [metric])
            XCTAssertGreaterThan(one.size.width, both.size.width)
            let bitmap = try draw(one)
            let left = Int(MenuBarLook.mark + MenuBarLook.gap) * scale
            let inked = (0..<bitmap.pixelsHigh).filter { y in
                (left..<bitmap.pixelsWide).contains { (bitmap.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.5 }
            }
            let top = try XCTUnwrap(inked.first), bottom = try XCTUnwrap(inked.last)
            XCTAssertEqual(CGFloat(top + bottom + 1) / 2, CGFloat(bitmap.pixelsHigh) / 2, accuracy: CGFloat(scale))
        }
    }

    private let scale = 4

    private func draw(_ image: NSImage) throws -> NSBitmapImageRep {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(image.size.width) * scale, pixelsHigh: Int(image.size.height) * scale,
                                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: CGRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    func test_화면_읽기는_항목과_값을_함께_읽는다() {
        XCTAssertEqual(StatusIcon.make(sample, showing: [.cpu, .memory]).accessibilityDescription, "Nook, CPU 15.4%, 메모리 79.7%")
    }
}

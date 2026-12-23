import CoreGraphics
import XCTest
@testable import NookModules

/// 셸과 모듈은 다른 프로세스라 신호 이름 · 실린 내용이 어긋나도 컴파일에 신호가 없다 (#1488).
final class ModuleSignalTests: XCTestCase {
    // 이름이 바뀌면 셸과 모듈 중 먼저 바뀐 쪽의 신호가 닿지 않는다.
    func test_신호_이름은_모듈의_번들_ID_아래_정해진_이름이다() {
        XCTAssertEqual(ModuleSignal.allCases.map { $0.name(.secrets).rawValue }, [
            "io.github.idean3885.nook.open", "io.github.idean3885.nook.panel", "io.github.idean3885.nook.close-panel",
            "io.github.idean3885.nook.settings", "io.github.idean3885.nook.report", "io.github.idean3885.nook.quit",
            "io.github.idean3885.nook.status", "io.github.idean3885.nook.panel-closed", "io.github.idean3885.nook.select-tab",
            "io.github.idean3885.nook.capture-began", "io.github.idean3885.nook.capture-ended",
            "io.github.idean3885.nook.metrics",
        ])
    }

    // Secrets 의 번들 ID 는 Capture 번들 ID 의 앞부분이다. 이름이 겹치면 한 모듈의 신호가 다른 모듈을 연다.
    func test_모듈끼리_신호_이름이_겹치지_않는다() {
        let names = Module.all.flatMap { module in ModuleSignal.allCases.map { $0.name(module) } }
        XCTAssertEqual(Set(names).count, names.count)
    }

    func test_상태는_실어_보낸_그대로_읽힌다() {
        for level in [ModuleStatus.Level.ok, .idle, .attention] {
            let status = ModuleStatus(level: level, text: "금고 잠김")
            XCTAssertEqual(ModuleStatus(status.info), status)
        }
    }

    // 상황: 업데이트가 Nook 만 바꾸고 안의 앱은 바꾸지 못했다.
    // 기대: 그 앱이 실행 중인 버전을 보이고 다르다고 표시한다. 버전을 알리지 않는 이전 앱도 다르다고 본다 (#1558).
    func test_실행_중인_버전이_Nook_과_다르면_표시한다() {
        func line(_ version: String?) -> ModuleVersionLine? {
            let status = ModuleStatus(level: .ok, text: "준비됨", version: version.flatMap(AppVersion.init))
            return .of(status: ModuleStatus(status.info), installed: "0.35.0", shell: "0.35.0")
        }
        XCTAssertEqual(line("0.35.0"), .init(text: "버전 0.35.0", isMismatch: false))
        XCTAssertEqual(line("0.34.0"), .init(text: "버전 0.34.0", isMismatch: true))
        XCTAssertEqual(line(nil)?.isMismatch, true)
        XCTAssertEqual(ModuleVersionLine.of(status: nil, installed: "0.34.0", shell: "0.35.0")?.text, "버전 0.34.0", "떠 있지 않으면 설치된 앱의 버전")
        XCTAssertNil(ModuleStatus(["level": "ok", "text": "준비됨", "version": "가짜 문구"])?.version)
    }

    // 아무 프로세스나 보낼 수 있어, 모르는 모양과 긴 문구는 셸 화면에 싣지 않는다.
    func test_모양이_다른_상태는_읽지_않는다() {
        XCTAssertNil(ModuleStatus([:]))
        XCTAssertNil(ModuleStatus(["level": "ok"]))
        XCTAssertNil(ModuleStatus(["level": "unknown", "text": "금고 열림"]))
        XCTAssertNil(ModuleStatus(["level": "ok", "text": String(repeating: "가", count: 81)]))
    }

    func test_아이콘_좌표는_실어_보낸_그대로_읽힌다() {
        // 왼쪽에 둔 보조 화면은 좌표가 음수다.
        for rect in [CGRect(x: 700, y: 875, width: 24, height: 24), CGRect(x: -320.5, y: 1055, width: 34, height: 22.5)] {
            XCTAssertEqual(PanelAnchor.rect(PanelAnchor.info(rect)), rect)
        }
    }

    func test_좌표가_없거나_넓이가_없으면_읽지_않는다() {
        XCTAssertNil(PanelAnchor.rect([:]))
        XCTAssertNil(PanelAnchor.rect(["anchor": "좌표 아님"]))
        XCTAssertNil(PanelAnchor.rect(PanelAnchor.info(.zero)))
    }

    func test_탭은_실어_보낸_그대로_읽힌다() {
        for tab in Module.all.map(PanelTab.module) + [.home] {
            XCTAssertEqual(PanelTab(tab.info), tab)
        }
    }

    func test_모르는_탭은_읽지_않는다() {
        XCTAssertNil(PanelTab([:]))
        XCTAssertNil(PanelTab(["tab": "unknown"]))
    }
}

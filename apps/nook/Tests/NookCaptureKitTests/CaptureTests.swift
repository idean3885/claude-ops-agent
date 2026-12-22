import AppKit
import XCTest
@testable import NookCaptureKit

final class CaptureTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 800, height: 600)
    private var window: NSWindow!
    private let suite = "NookCaptureTests"

    override func setUp() {
        ToolbarStyle.store = UserDefaults(suiteName: suite)!
        ToolbarStyle.store.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        window?.close()
        window = nil
        ToolbarStyle.store.removePersistentDomain(forName: suite)
        ToolbarStyle.store = .standard
    }

    private func makeView() -> CaptureView {
        window = NSWindow(contentRect: screen, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = CaptureView(frame: screen)
        window.contentView = view
        return view
    }

    private func drag(_ view: CaptureView, _ points: [CGPoint]) {
        func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: event(.leftMouseDown, points[0]))
        points.dropFirst().forEach { view.mouseDragged(with: event(.leftMouseDragged, $0)) }
        view.mouseUp(with: event(.leftMouseUp, points.last!))
    }

    private func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                         characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
    }

    private func textField(in view: CaptureView) -> NSTextField? {
        view.subviews.compactMap { $0 as? NSTextField }.first
    }

    /// 왼쪽 위 사분면(400×300 포인트)만 초록이고 나머지는 파랑인 2배 화면.
    private func shot() -> CGImage {
        let context = CGContext(data: nil, width: 1600, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1600, height: 1200))
        context.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 600, width: 800, height: 600))
        return context.makeImage()!
    }

    private func output(_ view: CaptureView) throws -> NSBitmapImageRep {
        let selection = try XCTUnwrap(view.selection)
        return NSBitmapImageRep(cgImage: try XCTUnwrap(CaptureOutput(screen: shot(), scale: 2, selection: selection, markups: view.markups)).image)
    }

    func test_어느_방향으로_끌어도_같은_영역이고_화면_밖은_잘린다() {
        let expected = CGRect(x: 10, y: 20, width: 90, height: 180)
        XCTAssertEqual(CaptureGeometry.selection(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 100, y: 200), in: screen), expected)
        XCTAssertEqual(CaptureGeometry.selection(from: CGPoint(x: 100, y: 200), to: CGPoint(x: 10, y: 20), in: screen), expected)
        XCTAssertEqual(CaptureGeometry.selection(from: CGPoint(x: 700, y: 500), to: CGPoint(x: 900, y: 900), in: screen),
                       CGRect(x: 700, y: 500, width: 100, height: 100))
    }

    func test_누르기만_하면_영역을_고르지_않는다() {
        XCTAssertNil(CaptureGeometry.selection(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 11, y: 12), in: screen))
    }

    func test_도구_막대는_화면_끝에서도_화면_안에_보인다() {
        let size = CGSize(width: 340, height: 34)
        for rect in [CGRect(x: 0, y: 0, width: 20, height: 20), CGRect(x: 780, y: 580, width: 20, height: 20), screen] {
            let origin = CaptureGeometry.toolbarOrigin(for: rect, size: size, in: screen)
            XCTAssertTrue(screen.contains(CGRect(origin: origin, size: size)), "\(rect)")
        }
    }

    func test_도구_막대는_영역의_오른쪽_끝에_붙는다() {
        let size = CGSize(width: 340, height: 34)
        func origin(_ rect: CGRect) -> CGPoint { CaptureGeometry.toolbarOrigin(for: rect, size: size, in: screen) }
        XCTAssertEqual(origin(CGRect(x: 100, y: 100, width: 400, height: 200)), CGPoint(x: 160, y: 300))
        XCTAssertEqual(origin(CGRect(x: 100, y: 300, width: 400, height: 290)), CGPoint(x: 160, y: 266), "아래 자리가 없으면 위에 붙는다")
        XCTAssertEqual(origin(CGRect(x: 700, y: 100, width: 50, height: 50)).x, 410)
        XCTAssertEqual(origin(CGRect(x: 20, y: 100, width: 50, height: 50)).x, 0, "왼쪽으로 넘치면 화면 안으로 당긴다")
    }

    func test_도구_막대에_덮인_꼭짓점_손잡이도_잡힌다() throws {
        let view = makeView()
        drag(view, [CGPoint(x: 150, y: 120), CGPoint(x: 720, y: 430)])
        view.layoutSubtreeIfNeeded()
        let toolbar = try XCTUnwrap(view.subviews.compactMap { $0 as? CaptureToolbar }.first)
        func hit(_ point: CGPoint) -> NSView? { view.hitTest(view.superview!.convert(point, from: view)) }
        XCTAssertTrue(toolbar.frame.contains(CGPoint(x: 718, y: 432)))
        XCTAssertTrue(hit(CGPoint(x: 718, y: 432)) === view)
        XCTAssertTrue(hit(CGPoint(x: 700, y: 447))?.isDescendant(of: toolbar) == true)
    }

    func test_고른_영역의_픽셀을_줄이지_않고_그_자리를_담는다() throws {
        // 초록과 파랑의 경계를 걸쳐 고른다. 위아래가 뒤집히면 왼쪽 위가 초록이 아니다.
        let selection = CGRect(x: 350, y: 250, width: 100, height: 100)
        let output = try XCTUnwrap(CaptureOutput(screen: shot(), scale: 2, selection: selection, markups: []))
        XCTAssertEqual([output.image.width, output.image.height], [200, 200])
        let bitmap = NSBitmapImageRep(cgImage: output.image)
        XCTAssertGreaterThan(try XCTUnwrap(bitmap.colorAt(x: 10, y: 10)).greenComponent, 0.9)
        XCTAssertGreaterThan(try XCTUnwrap(bitmap.colorAt(x: 190, y: 190)).blueComponent, 0.9)
        XCTAssertEqual(NSBitmapImageRep(data: try XCTUnwrap(output.png))?.size, NSSize(width: 100, height: 100))
    }

    func test_그린_사각형이_결과_이미지의_같은_자리에_남는다() throws {
        let view = makeView()
        drag(view, [CGPoint(x: 350, y: 250), CGPoint(x: 450, y: 350)])
        view.tool = .box
        drag(view, [CGPoint(x: 360, y: 260), CGPoint(x: 400, y: 280)])
        // 윗변 가운데 (380, 260) → 이미지 (60, 20)
        let edge = try XCTUnwrap(output(view).colorAt(x: 60, y: 20))
        XCTAssertGreaterThan(edge.redComponent, 0.8)
        XCTAssertLessThan(edge.greenComponent, 0.5)
    }

    func test_채우기로_가린_자리에는_원래_화면이_조금도_남지_않는다() throws {
        let view = makeView()
        drag(view, [CGPoint(x: 350, y: 250), CGPoint(x: 450, y: 350)])
        view.tool = .box
        drag(view, [CGPoint(x: 400.4, y: 290.6), CGPoint(x: 360.3, y: 260.7)])
        view.toggleFill()
        let bitmap = try output(view)
        // 가린 자리는 모두 같은 불투명한 색이다. 아래가 초록에서 파랑으로 바뀌는 자리까지 덮으므로 조금이라도 비치면 색이 달라진다.
        let fill = try XCTUnwrap(bitmap.colorAt(x: 60, y: 50))
        XCTAssertGreaterThan(fill.redComponent, 0.8)
        // 끈 범위 360.3...400.4 × 260.7...290.6 을 모두 덮는 픽셀 20...100 × 20...80
        for x in 20..<102 {
            for y in 20..<82 {
                let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y))
                guard color == fill, color.alphaComponent == 1 else { return XCTFail("(\(x), \(y)) 에 원래 화면이 비친다: \(color)") }
            }
        }
        XCTAssertGreaterThan(try XCTUnwrap(bitmap.colorAt(x: 10, y: 10)).greenComponent, 0.9)
    }

    func test_그려_둔_사각형을_채웠다가_비우고_하나씩_취소한다() {
        let view = makeView()
        drag(view, [CGPoint(x: 100, y: 100), CGPoint(x: 500, y: 500)])
        let first = CGRect(x: 120, y: 120, width: 60, height: 40)
        let second = CGRect(x: 300, y: 300, width: 50, height: 50)
        view.tool = .box
        drag(view, [CGPoint(x: 120, y: 120), CGPoint(x: 180, y: 160)])
        view.keyDown(with: key(49))
        XCTAssertEqual(view.markups, [Markup(.box(first, filled: true))])
        view.keyDown(with: key(49))
        XCTAssertEqual(view.markups, [Markup(.box(first, filled: false))])
        drag(view, [CGPoint(x: 300, y: 300), CGPoint(x: 350, y: 350)])
        // 먼저 그린 것을 눌러 고르면 그것만 바뀐다. 도구를 꺼도 고를 수 있다.
        view.tool = nil
        drag(view, [CGPoint(x: 150, y: 140)])
        view.toggleFill()
        XCTAssertEqual(view.markups, [Markup(.box(first, filled: true)), Markup(.box(second, filled: false))])
        _ = view.performKeyEquivalent(with: key(6, .command))
        XCTAssertEqual(view.markups, [Markup(.box(first, filled: false)), Markup(.box(second, filled: false))])
        _ = view.performKeyEquivalent(with: key(6, .command))
        XCTAssertEqual(view.markups, [Markup(.box(first, filled: false))])
    }

    func test_네_꼭짓점을_끌면_맞은편은_그대로이고_영역이_바뀐다() {
        for (corner, target, expected) in [
            (CGPoint(x: 200, y: 200), CGPoint(x: 150, y: 120), CGRect(x: 150, y: 120, width: 250, height: 280)),
            (CGPoint(x: 400, y: 200), CGPoint(x: 500, y: 120), CGRect(x: 200, y: 120, width: 300, height: 280)),
            (CGPoint(x: 200, y: 400), CGPoint(x: 150, y: 450), CGRect(x: 150, y: 200, width: 250, height: 250)),
            (CGPoint(x: 400, y: 400), CGPoint(x: 900, y: 900), CGRect(x: 200, y: 200, width: 600, height: 400)),
        ] {
            let view = makeView()
            drag(view, [CGPoint(x: 200, y: 200), CGPoint(x: 400, y: 400)])
            drag(view, [corner, target])
            XCTAssertEqual(view.selection, expected, "\(corner)")
            window.close()
        }
    }

    // 상황: 영역 (200, 200)-(400, 400) 을 고른 뒤 네 변의 꼭짓점이 아닌 자리를 잡고 대각선으로 끈다 (#1552).
    // 기대: 잡은 변만 움직이고 다른 축은 그대로다. 꼭짓점만 잡을 수 있으면 한 방향만 넓히려 해도 두 방향이 함께 바뀐다.
    func test_네_변을_끌면_그_방향으로만_영역이_바뀐다() {
        for (edge, target, expected) in [
            (CGPoint(x: 260, y: 200), CGPoint(x: 900, y: 120), CGRect(x: 200, y: 120, width: 200, height: 280)),
            (CGPoint(x: 330, y: 400), CGPoint(x: 10, y: 450), CGRect(x: 200, y: 200, width: 200, height: 250)),
            (CGPoint(x: 200, y: 300), CGPoint(x: 150, y: 10), CGRect(x: 150, y: 200, width: 250, height: 200)),
            (CGPoint(x: 400, y: 260), CGPoint(x: 520, y: 700), CGRect(x: 200, y: 200, width: 320, height: 200)),
        ] {
            let view = makeView()
            drag(view, [CGPoint(x: 200, y: 200), CGPoint(x: 400, y: 400)])
            drag(view, [edge, target])
            XCTAssertEqual(view.selection, expected, "\(edge)")
            window.close()
        }
    }

    // 상황: 그려 둔 사각형 (200, 200)-(300, 300) 의 오른쪽 변 가운데를 잡고 오른쪽 아래로 끈다.
    // 기대: 폭만 넓어지고 높이 · 위치는 그대로다.
    func test_그려_둔_사각형의_변을_끌면_그_방향으로만_크기가_바뀐다() {
        let view = makeView()
        drag(view, [CGPoint(x: 100, y: 100), CGPoint(x: 500, y: 500)])
        view.tool = .box
        drag(view, [CGPoint(x: 200, y: 200), CGPoint(x: 300, y: 300)])
        drag(view, [CGPoint(x: 300, y: 250), CGPoint(x: 360, y: 290)])
        XCTAssertEqual(view.markups.first?.box, CGRect(x: 200, y: 200, width: 160, height: 100))
    }

    // 상황: 영역을 고른 뒤 그 안을 잡고 끈다.
    // 기대: 크기는 그대로이고 자리만 바뀐다. 화면 밖으로는 나가지 않고, 누르기만 하면 그대로다.
    func test_영역_안쪽을_끌면_크기_그대로_옮겨진다() {
        let view = makeView()
        drag(view, [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 250)])
        drag(view, [CGPoint(x: 200, y: 200), CGPoint(x: 220, y: 190), CGPoint(x: 250, y: 260)])
        XCTAssertEqual(view.selection, CGRect(x: 150, y: 160, width: 200, height: 150))
        drag(view, [CGPoint(x: 200, y: 200)])
        XCTAssertEqual(view.selection, CGRect(x: 150, y: 160, width: 200, height: 150))
        drag(view, [CGPoint(x: 200, y: 200), CGPoint(x: 790, y: -500)])
        XCTAssertEqual(view.selection, CGRect(x: 600, y: 0, width: 200, height: 150))
        drag(view, [CGPoint(x: 100, y: 300), CGPoint(x: 200, y: 400)])
        XCTAssertEqual(view.selection, CGRect(x: 100, y: 300, width: 100, height: 100), "영역 밖을 끌면 새로 고른다")
    }

    func test_표시를_그린_뒤_영역을_옮겨도_표시는_화면의_그_자리에_남는다() {
        let view = makeView()
        drag(view, [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 300)])
        view.tool = .line
        drag(view, [CGPoint(x: 150, y: 150), CGPoint(x: 200, y: 150)])
        XCTAssertEqual(view.selection, CGRect(x: 100, y: 100, width: 200, height: 200), "도구를 쓰는 중에는 옮기지 않고 그린다")
        let drawn = view.markups
        view.tool = nil
        drag(view, [CGPoint(x: 250, y: 250), CGPoint(x: 270, y: 260)])
        XCTAssertEqual(view.selection, CGRect(x: 120, y: 110, width: 200, height: 200))
        XCTAssertEqual(view.markups, drawn)
    }

    // 상황: 큰 화면 여러 개에서 캡처를 시작한다.
    // 기대: 화면만 한 뷰는 draw(_:) 로 칠하지 않는다. 칠하면 그것만으로 1초가 넘게 걸려 선택 화면이 늦게 뜬다.
    func test_화면을_덮는_뷰는_직접_칠하지_않는다() {
        func draws(_ view: NSView) -> Bool {
            class_getInstanceMethod(type(of: view), #selector(NSView.draw(_:))) != class_getInstanceMethod(NSView.self, #selector(NSView.draw(_:)))
        }
        let view = makeView()
        let half = screen.width * screen.height / 2
        let large = ([view] + descendants(NSView.self, in: view)).filter { !$0.isHidden && $0.frame.width * $0.frame.height > half }
        XCTAssertGreaterThanOrEqual(large.count, 2, "화면 전체와 어두운 막")
        XCTAssertEqual(large.filter(draws).map { "\(type(of: $0))" }, [])
    }

    func test_영역_밖을_덮는_조각은_영역을_빼고_화면을_꼭_채운다() {
        let hole = CGRect(x: 100, y: 50, width: 200, height: 300)
        let parts = CaptureGeometry.outside(of: hole, in: screen)
        XCTAssertEqual(parts.map { $0.width * $0.height }.reduce(0, +), screen.width * screen.height - hole.width * hole.height)
        for (index, part) in parts.enumerated() {
            XCTAssertTrue(screen.contains(part))
            for other in parts[(index + 1)...] + [hole] { XCTAssertTrue(part.intersection(other).isEmpty) }
        }
    }

    func test_표시를_그린_뒤_영역을_넓혀도_표시는_화면의_그_자리에_남는다() {
        let view = makeView()
        drag(view, [CGPoint(x: 200, y: 200), CGPoint(x: 400, y: 400)])
        view.tool = .box
        drag(view, [CGPoint(x: 250, y: 250), CGPoint(x: 300, y: 300)])
        drag(view, [CGPoint(x: 203, y: 198), CGPoint(x: 100, y: 100)])
        XCTAssertEqual(view.selection, CGRect(x: 100, y: 100, width: 300, height: 300))
        XCTAssertEqual(view.markups, [Markup(.box(CGRect(x: 250, y: 250, width: 50, height: 50), filled: false))])
        XCTAssertEqual(view.tool, .box)
    }

    func test_직선은_화살촉_없이_두_점을_잇는다() throws {
        let view = makeView()
        drag(view, [CGPoint(x: 350, y: 250), CGPoint(x: 450, y: 350)])
        view.tool = .line
        drag(view, [CGPoint(x: 360, y: 280), CGPoint(x: 380, y: 270), CGPoint(x: 400, y: 280)])
        XCTAssertEqual(view.markups, [Markup(.line(from: CGPoint(x: 360, y: 280), to: CGPoint(x: 400, y: 280)))])
        let bitmap = try output(view)
        XCTAssertGreaterThan(try XCTUnwrap(bitmap.colorAt(x: 60, y: 60)).redComponent, 0.8)
        // 화살표라면 끝에서 뒤로 12, 옆으로 7 떨어진 자리(388, 273)에 촉이 있다.
        XCTAssertLessThan(try XCTUnwrap(bitmap.colorAt(x: 76, y: 46)).redComponent, 0.2)
    }

    func test_펜은_지나간_자리를_모두_잇는다() {
        let view = makeView()
        drag(view, [CGPoint(x: 100, y: 100), CGPoint(x: 600, y: 500)])
        view.tool = .pen
        let path = [CGPoint(x: 200, y: 200), CGPoint(x: 220, y: 240), CGPoint(x: 260, y: 210), CGPoint(x: 300, y: 260)]
        drag(view, path)
        XCTAssertEqual(view.markups.count, 1)
        guard case .pen(let points)? = view.markups.first?.shape else { return XCTFail("펜 표시가 남지 않았다") }
        XCTAssertEqual(Array(points.prefix(path.count)), path)
    }

    // 도구 막대의 세 버튼과 ⌘S 가 저마다 자기 일을 부른다. 뒤바뀌면 저장하려다 화면에 고정된다.
    func test_끝내는_버튼은_저마다_핀_저장_복사를_부른다() throws {
        let view = makeView()
        var actions: [CaptureView.Action] = []
        view.onAction = { actions.append($0) }
        drag(view, [CGPoint(x: 100, y: 100), CGPoint(x: 600, y: 400)])
        hoverButtons(in: view).suffix(3).forEach { $0.performClick(nil) }
        _ = view.performKeyEquivalent(with: key(1, .command))
        XCTAssertEqual(actions, [.pin, .save, .copy, .save])
    }

    func test_취소한_표시는_순서대로_다시_실행하고_새로_그리면_되살리지_않는다() {
        let view = makeView()
        let undo = key(6, .command), redo = key(6, [.command, .shift, .capsLock])
        drag(view, [CGPoint(x: 100, y: 100), CGPoint(x: 500, y: 500)])
        view.tool = .box
        drag(view, [CGPoint(x: 120, y: 120), CGPoint(x: 180, y: 160)])
        view.toggleFill()
        view.tool = .line
        drag(view, [CGPoint(x: 200, y: 200), CGPoint(x: 300, y: 200)])
        let box = CGRect(x: 120, y: 120, width: 60, height: 40)
        let line = Markup(.line(from: CGPoint(x: 200, y: 200), to: CGPoint(x: 300, y: 200)))
        let states: [[Markup]] = [[], [Markup(.box(box, filled: false))], [Markup(.box(box, filled: true))], [Markup(.box(box, filled: true)), line]]
        for state in states.dropLast().reversed() {
            XCTAssertTrue(view.performKeyEquivalent(with: undo))
            XCTAssertEqual(view.markups, state)
        }
        _ = view.performKeyEquivalent(with: undo)   // 더 취소할 것이 없다.
        for state in states.dropFirst() {
            XCTAssertTrue(view.performKeyEquivalent(with: redo))
            XCTAssertEqual(view.markups, state)
        }
        _ = view.performKeyEquivalent(with: redo)   // 더 되살릴 것이 없다.
        XCTAssertEqual(view.markups, states[3])
        // 취소한 뒤 새로 그리면 그 뒤의 것은 되살리지 않는다.
        _ = view.performKeyEquivalent(with: undo)
        let other = Markup(.line(from: CGPoint(x: 200, y: 300), to: CGPoint(x: 300, y: 300)))
        drag(view, [CGPoint(x: 200, y: 300), CGPoint(x: 300, y: 300)])
        _ = view.performKeyEquivalent(with: redo)
        XCTAssertEqual(view.markups, [Markup(.box(box, filled: true)), other])
        XCTAssertEqual(view.selection, CGRect(x: 100, y: 100, width: 400, height: 400))
    }

    func test_그려_둔_사각형의_꼭짓점을_끌면_크기가_안쪽을_끌면_자리가_바뀐다() {
        let view = makeView()
        let undo = key(6, .command)
        drag(view, [CGPoint(x: 100, y: 100), CGPoint(x: 500, y: 500)])
        view.tool = .box
        drag(view, [CGPoint(x: 200, y: 200), CGPoint(x: 260, y: 240)])
        drag(view, [CGPoint(x: 261, y: 241), CGPoint(x: 280, y: 280), CGPoint(x: 300, y: 300)])
        XCTAssertEqual(view.markups, [Markup(.box(CGRect(x: 200, y: 200, width: 100, height: 100), filled: false))])
        view.toggleFill()
        drag(view, [CGPoint(x: 250, y: 250), CGPoint(x: 260, y: 260), CGPoint(x: 300, y: 270)])
        XCTAssertEqual(view.markups, [Markup(.box(CGRect(x: 250, y: 220, width: 100, height: 100), filled: true))])
        // 화면 밖으로는 나가지 않는다.
        drag(view, [CGPoint(x: 300, y: 270), CGPoint(x: -500, y: 270)])
        XCTAssertEqual(view.markups[0].box, CGRect(x: 0, y: 220, width: 100, height: 100))
        // 끄는 동안 여러 번 바뀌어도 한 번에 취소한다. 영역은 그대로다.
        _ = view.performKeyEquivalent(with: undo)
        XCTAssertEqual(view.markups[0].box, CGRect(x: 250, y: 220, width: 100, height: 100))
        _ = view.performKeyEquivalent(with: undo)
        XCTAssertEqual(view.markups[0].box, CGRect(x: 200, y: 200, width: 100, height: 100))
        _ = view.performKeyEquivalent(with: undo)
        _ = view.performKeyEquivalent(with: undo)
        XCTAssertEqual(view.markups, [Markup(.box(CGRect(x: 200, y: 200, width: 60, height: 40), filled: false))])
        XCTAssertEqual(view.selection, CGRect(x: 100, y: 100, width: 400, height: 400))
    }

    func test_고르지_않은_사각형_안에서_끌면_새_사각형을_그린다() {
        let view = makeView()
        drag(view, [CGPoint(x: 100, y: 100), CGPoint(x: 500, y: 500)])
        view.tool = .box
        drag(view, [CGPoint(x: 200, y: 200), CGPoint(x: 400, y: 400)])
        drag(view, [CGPoint(x: 450, y: 450)])   // 빈 곳을 눌러 고른 것을 푼다.
        drag(view, [CGPoint(x: 250, y: 250), CGPoint(x: 300, y: 300)])
        XCTAssertEqual(view.markups.compactMap(\.box), [CGRect(x: 200, y: 200, width: 200, height: 200), CGRect(x: 250, y: 250, width: 50, height: 50)])
    }

    func test_색은_고른_사각형과_다음_표시에_적용되고_취소할_수_있다() {
        let view = makeView()
        drag(view, [CGPoint(x: 100, y: 100), CGPoint(x: 500, y: 500)])
        view.tool = .box
        drag(view, [CGPoint(x: 200, y: 200), CGPoint(x: 260, y: 240)])
        XCTAssertEqual(view.markups.map(\.color), [.red])
        view.pickColor(.blue)
        view.tool = .line
        drag(view, [CGPoint(x: 300, y: 300), CGPoint(x: 400, y: 300)])
        XCTAssertEqual(view.markups.map(\.color), [.blue, .blue])
        _ = view.performKeyEquivalent(with: key(6, .command))
        _ = view.performKeyEquivalent(with: key(6, .command))
        XCTAssertEqual(view.markups.map(\.color), [.red])
    }

    func test_모든_색은_불투명하다() {
        XCTAssertEqual(MarkupColor.allCases.map { $0.value.alphaComponent }, MarkupColor.allCases.map { _ in 1 })
    }

    func test_표시를_그린_뒤_도구를_끄고_끌어도_영역과_표시를_잃지_않는다() {
        let view = makeView()
        drag(view, [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 300)])
        view.tool = .arrow
        drag(view, [CGPoint(x: 120, y: 120), CGPoint(x: 200, y: 200)])
        view.tool = nil
        drag(view, [CGPoint(x: 400, y: 400), CGPoint(x: 500, y: 500)])
        XCTAssertEqual(view.selection, CGRect(x: 100, y: 100, width: 200, height: 200))
        XCTAssertEqual(view.markups, [Markup(.arrow(from: CGPoint(x: 120, y: 120), to: CGPoint(x: 200, y: 200)))])
        XCTAssertTrue(view.performKeyEquivalent(with: key(6, .command)))
        XCTAssertEqual(view.markups, [])
    }

    func test_텍스트는_입력을_끝내면_한_번만_남고_Esc_는_그_입력만_버린다() throws {
        let view = makeView()
        var actions: [CaptureView.Action] = []
        view.onAction = { actions.append($0) }
        drag(view, [CGPoint(x: 100, y: 100), CGPoint(x: 400, y: 300)])
        view.tool = .text
        drag(view, [CGPoint(x: 120, y: 120)])
        try XCTUnwrap(textField(in: view)).stringValue = "여기"
        drag(view, [CGPoint(x: 200, y: 200)])
        XCTAssertEqual(view.markups.count, 1)
        guard case .text("여기", _) = view.markups.first?.shape else { return XCTFail("\(view.markups)") }
        drag(view, [CGPoint(x: 200, y: 200)])
        try XCTUnwrap(textField(in: view)).stringValue = "버림"
        view.cancelOperation(nil)
        XCTAssertEqual(view.markups.count, 1)
        XCTAssertEqual(actions, [])
        view.cancelOperation(nil)
        XCTAssertEqual(actions, [.cancel])
    }

    func test_영역을_고르기_전에는_복사하지_않고_고른_뒤_Return_은_복사한다() {
        let view = makeView()
        var actions: [CaptureView.Action] = []
        view.onAction = { actions.append($0) }
        view.keyDown(with: key(36))
        XCTAssertEqual(actions, [])
        drag(view, [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 300)])
        view.keyDown(with: key(36))
        XCTAssertEqual(actions, [.copy])
    }

    private func hoverButtons(in view: NSView) -> [HoverButton] {
        view.subviews.flatMap { ($0 as? HoverButton).map { [$0] } ?? hoverButtons(in: $0) }
    }

    private func pixels(_ view: NSView) throws -> Data {
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    private func hover(_ button: HoverButton, _ type: NSEvent.EventType) {
        let event = NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
        type == .mouseEntered ? button.mouseEntered(with: event) : button.mouseExited(with: event)
    }

    func test_누를_수_있는_버튼만_마우스를_올린_동안_배경이_보인다() throws {
        let view = makeView()
        drag(view, [CGPoint(x: 150, y: 120), CGPoint(x: 620, y: 430)])
        view.layoutSubtreeIfNeeded()
        let buttons = hoverButtons(in: view)
        XCTAssertEqual(buttons.count, 16)
        XCTAssertEqual(buttons.suffix(4).map(\.toolTip), ["도구 막대 설정", "화면 위에 고정", "저장 (⌘S)", "복사 (Return)"],
                       "복사가 맨 끝, 설정은 캡처를 끝내는 버튼들 앞")
        let pen = try XCTUnwrap(buttons.first { $0.toolTip == "펜" })
        let undo = try XCTUnwrap(buttons.first { $0.toolTip?.hasPrefix("실행 취소") == true })
        XCTAssertFalse(undo.isEnabled)
        for (button, changes) in [(pen, true), (undo, false)] {
            let before = try pixels(button)
            hover(button, .mouseEntered)
            XCTAssertEqual(try pixels(button) != before, changes, button.toolTip ?? "")
            hover(button, .mouseExited)
            XCTAssertEqual(try pixels(button), before)
        }
        // 올려 둔 채 도구 막대가 숨어도 배경이 남지 않는다.
        hover(pen, .mouseEntered)
        pen.superview?.superview?.isHidden = true
        XCTAssertFalse(pen.isHovering)
    }

    private func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { ($0 as? T).map { [$0] } ?? descendants(type, in: $0) }
    }

    func test_톱니바퀴를_누르면_도구_막대_아래로_설정이_이어지고_바꾼_값을_기억한다() throws {
        let view = makeView()
        drag(view, [CGPoint(x: 150, y: 120), CGPoint(x: 620, y: 430)])
        let toolbar = try XCTUnwrap(descendants(CaptureToolbar.self, in: view).first)
        let closed = toolbar.frame
        let gear = try XCTUnwrap(hoverButtons(in: view).first { $0.toolTip == "도구 막대 설정" })
        gear.performClick(nil)
        XCTAssertEqual(toolbar.frame.origin, closed.origin, "도구 막대는 그 자리에 있고 아래로만 늘어난다")
        XCTAssertEqual(toolbar.frame.height, closed.height + ToolbarSettings.height)
        XCTAssertEqual(toolbar.frame.width, closed.width)
        XCTAssertEqual(ToolbarStyle.load(), .standard)
        let brightness = try XCTUnwrap(descendants(NSSlider.self, in: toolbar).first)
        brightness.doubleValue = 0.3
        _ = brightness.sendAction(brightness.action, to: brightness.target)
        XCTAssertEqual(ToolbarStyle.load().brightness, 0.3, accuracy: 0.001)
        XCTAssertEqual(toolbar.appearance?.name, .darkAqua)
        try XCTUnwrap(hoverButtons(in: toolbar).first { $0.title == "기본값으로" }).performClick(nil)
        XCTAssertEqual(ToolbarStyle.load(), .standard)
        // Esc 는 설정만 닫고 캡처는 남는다.
        var action: CaptureView.Action?
        view.onAction = { action = $0 }
        view.cancelOperation(nil)
        XCTAssertEqual(toolbar.frame, closed)
        XCTAssertNil(action)
    }

    // 상황: 캡처 화면이 떴는데 커서가 아직 화살표다.
    // 기대: 고르기 전까지 할 일이 보인다. 없으면 멈춘 것으로 보인다. 고르는 동안에는 가리지 않는다.
    func test_고르기_전에는_할_일이_화면_가운데에_보인다() throws {
        let view = makeView()
        XCTAssertTrue(view.showsHint)
        let waiting = try pixels(view)
        view.clear()   // 다른 화면에서 고르기 시작했다.
        XCTAssertFalse(view.showsHint)
        XCTAssertNotEqual(try pixels(view), waiting)
        drag(view, [CGPoint(x: 10, y: 10), CGPoint(x: 11, y: 11)])
        XCTAssertTrue(view.showsHint, "누르기만 하면 다시 보인다")
        drag(view, [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 300)])
        XCTAssertFalse(view.showsHint)
        if let path = ProcessInfo.processInfo.environment["NOOK_CAPTURE_HINT"] {
            try waiting.write(to: URL(fileURLWithPath: path))
        }
    }

    /// 사람이 볼 화면을 파일로 남긴다. NOOK_CAPTURE_SNAPSHOT=<경로> 일 때만 돈다.
    func test_화면_모습을_파일로_남긴다() throws {
        guard let path = ProcessInfo.processInfo.environment["NOOK_CAPTURE_SNAPSHOT"] else { throw XCTSkip("경로 없음") }
        let view = makeView()
        drag(view, [CGPoint(x: 150, y: 120), CGPoint(x: 620, y: 430)])
        view.tool = .box
        drag(view, [CGPoint(x: 190, y: 160), CGPoint(x: 330, y: 250)])
        drag(view, [CGPoint(x: 190, y: 300), CGPoint(x: 340, y: 330)])
        view.toggleFill()
        view.tool = .pen
        drag(view, stride(from: 0, to: 120, by: 4).map { CGPoint(x: 400 + CGFloat($0), y: 330 + sin(CGFloat($0) / 10) * 20) })
        view.tool = .line
        drag(view, [CGPoint(x: 400, y: 390), CGPoint(x: 560, y: 390)])
        view.tool = .text
        drag(view, [CGPoint(x: 420, y: 170)])
        textField(in: view)?.stringValue = "여기를 봅니다"
        view.tool = .arrow
        drag(view, [CGPoint(x: 420, y: 200), CGPoint(x: 340, y: 210)])
        view.tool = .box
        drag(view, [CGPoint(x: 200, y: 310)])
        if let arrow = hoverButtons(in: view).first(where: { $0.toolTip == "화살표" }) { hover(arrow, .mouseEntered) }
        if let dark = ProcessInfo.processInfo.environment["NOOK_CAPTURE_SETTINGS"] {
            hoverButtons(in: view).first { $0.toolTip == "도구 막대 설정" }?.performClick(nil)
            if dark == "dark", let slider = descendants(NSSlider.self, in: view).first {
                slider.doubleValue = 0.3
                _ = slider.sendAction(slider.action, to: slider.target)
            }
        }
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }
}

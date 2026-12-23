import XCTest
@testable import NookModules

/// 사람이 바꾼 전역 단축키 (#1552).
final class HotKeySettingsTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-hotkeys-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let captureKey = HotKey(keyCode: 0x7A, key: "fn F1")
    private let commandShift4 = HotKey(keyCode: 0x15, shift: true, command: true, key: "4")

    // 상황: 처음 설치했거나 설정 파일이 깨졌다.
    // 기대: 모든 모듈이 기본 단축키를 쓴다. 파일 문제로 단축키가 사라지면 캡처를 시작할 길이 없다.
    func test_설정_파일이_없거나_깨지면_기본_단축키를_쓴다() throws {
        let url = HotKeySettings.url(in: directory)
        XCTAssertEqual(HotKeySettings.load(from: url).hotKey(for: .capture), Module.capture.hotKey)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: url)
        XCTAssertEqual(HotKeySettings.load(from: url).hotKey(for: .capture), Module.capture.hotKey)
    }

    // 상황: 캡처 단축키를 ⇧⌘4 로 바꾸고 셸을 다시 시작한다.
    // 기대: 다시 읽어도 ⇧⌘4 이고, 「기본값으로」를 누르면 fn F1 로 돌아간다.
    func test_바꾼_단축키는_다시_읽어도_남고_기본값으로_되돌린다() throws {
        let url = HotKeySettings.url(in: directory)
        var settings = HotKeySettings()
        settings.set(commandShift4, for: .capture)
        try settings.save(to: url)

        var loaded = HotKeySettings.load(from: url)
        XCTAssertEqual(loaded.hotKey(for: .capture), commandShift4)
        XCTAssertTrue(loaded.isCustom(.capture))
        XCTAssertEqual(loaded.hotKey(for: .secrets), Module.secrets.hotKey, "다른 모듈은 그대로")

        loaded.reset(.capture)
        XCTAssertEqual(loaded.hotKey(for: .capture), Module.capture.hotKey)
        XCTAssertFalse(loaded.isCustom(.capture))
    }

    // 기본값과 같은 키를 고르면 바꾼 것으로 남기지 않는다. 남기면 기본값이 바뀌는 업데이트를 받지 못한다.
    func test_기본값과_같은_키는_바꾼_것으로_남기지_않는다() {
        var settings = HotKeySettings()
        settings.set(HotKey(keyCode: 0x7A, key: "fn F1"), for: .capture)
        XCTAssertFalse(settings.isCustom(.capture))
    }

    // 상황: 수식 키 없이 글자 하나를 누른다.
    // 기대: 거부한다. 전역 단축키로 잡으면 그 글자를 어느 앱에서도 입력할 수 없다. F 키는 혼자 써도 된다.
    func test_수식_키_없는_글자는_거부하고_F_키는_받는다() {
        let settings = HotKeySettings()
        XCTAssertEqual(settings.rejection(HotKey(keyCode: 0x00, key: "A"), for: .capture), .needsModifier)
        XCTAssertNil(settings.rejection(HotKey(keyCode: 0x60, key: "fn F5"), for: .capture))
        XCTAssertNil(settings.rejection(commandShift4, for: .capture))
    }

    // 상황: ⇧ 만 함께 눌러 글자를 고른다.
    // 기대: 거부한다. 받으면 그 대문자를 어느 앱에서도 입력할 수 없다. F 키는 ⇧ 와 함께 써도 된다 (#1558).
    func test_시프트만_함께_누른_글자는_거부한다() {
        let settings = HotKeySettings()
        XCTAssertEqual(settings.rejection(HotKey(keyCode: 0x00, shift: true, key: "A"), for: .capture), .needsModifier)
        XCTAssertNil(settings.rejection(HotKey(keyCode: 0x60, shift: true, key: "fn F5"), for: .capture))
        XCTAssertNil(settings.rejection(HotKey(keyCode: 0x00, option: true, shift: true, key: "A"), for: .capture))
    }

    // 상황: 캡처 단축키를 Secrets 와 같은 ⌃⌥⌘L 로 고른다.
    // 기대: 거부하고 겹치는 모듈을 알린다. 받으면 한 키가 두 앱을 함께 연다. 표시 이름이 달라도 같은 키다.
    func test_다른_모듈과_같은_키는_거부한다() {
        let settings = HotKeySettings()
        let sameAsSecrets = HotKey(keyCode: 0x25, control: true, option: true, command: true, key: "l")
        XCTAssertEqual(settings.rejection(sameAsSecrets, for: .capture), .taken(by: .secrets))
        XCTAssertNil(settings.rejection(captureKey, for: .capture), "자기 키는 겹침이 아니다")
    }

    func test_키_이름은_F_키에_fn_을_붙이고_글자는_대문자로_쓴다() {
        XCTAssertEqual(HotKeyNames.name(keyCode: 0x7A, characters: "\u{F704}"), "fn F1")
        XCTAssertEqual(HotKeyNames.name(keyCode: 0x15, characters: "4"), "4")
        XCTAssertEqual(HotKeyNames.name(keyCode: 0x00, characters: "a"), "A")
        XCTAssertEqual(HotKeyNames.name(keyCode: 0x31, characters: " "), "Space")
        XCTAssertNil(HotKeyNames.name(keyCode: 0x3F, characters: nil))
    }

    // 상황: Capture 를 다른 키로 바꾼 뒤 Secrets 를 Capture 의 기본 키(fn F1)로 바꾸고, Capture 에서 「기본값으로」를 누른다.
    // 기대: 기본 키도 다른 모듈과 겹침을 판정해 거부한다. 판정 없이 저장하면 두 모듈이 같은 키가 된다 (#1552).
    func test_기본값으로_돌릴_때도_다른_모듈이_그_기본_키를_쓰면_거부한다() {
        var settings = HotKeySettings()
        settings.set(HotKey(keyCode: 0x15, shift: true, command: true, key: "4"), for: .capture)
        settings.set(captureKey, for: .secrets)
        XCTAssertEqual(settings.rejection(captureKey, for: .capture), .taken(by: .secrets))
        XCTAssertNil(HotKeySettings().rejection(captureKey, for: .capture))
    }
}

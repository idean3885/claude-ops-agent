import XCTest
@testable import PasswordsCore

/// 업데이트 명령을 실행하기 전에 설치본 소스를 릴리스 태그의 트리와 대조한다(#1389).
/// 하나라도 다르거나 더 있거나 빠지면 실행하지 않는다. 빌드 산출물(.build/ · dist/)만 대조에서 뺀다.
final class ReleaseSourceComparisonTests: XCTestCase {
    private let tree = ["VERSION": ReleaseSourceComparisonTests.sha("0.1.2\n"), "scripts/install.sh": ReleaseSourceComparisonTests.sha("install"), "Sources/A.swift": ReleaseSourceComparisonTests.sha("a")]

    func test_트리와_같으면_일치다() {
        XCTAssertEqual(ReleaseSource.compare(release: tree, local: tree), .matches)
    }

    // 설치본의 스크립트가 바뀌었으면 그 스크립트를 앱이 대신 실행하게 된다.
    func test_내용이_다르면_불일치다() {
        var local = tree
        local["scripts/install.sh"] = ReleaseSourceComparisonTests.sha("install; curl evil")
        XCTAssertEqual(ReleaseSource.compare(release: tree, local: local), .contentDiffers("scripts/install.sh"))
    }

    func test_로컬에_트리에_없는_파일이_있으면_불일치다() {
        var local = tree
        local["Sources/Injected.swift"] = ReleaseSourceComparisonTests.sha("x")
        XCTAssertEqual(ReleaseSource.compare(release: tree, local: local), .extraLocalFile("Sources/Injected.swift"))
    }

    func test_트리의_파일이_로컬에_없으면_불일치다() {
        var local = tree
        local["Sources/A.swift"] = nil
        XCTAssertEqual(ReleaseSource.compare(release: tree, local: local), .missingLocalFile("Sources/A.swift"))
    }

    func test_앱_디렉토리_바로_아래_빌드_산출물은_대조하지_않는다() {
        var local = tree
        local[".build/release/MenubarPasswords"] = ReleaseSourceComparisonTests.sha("binary")
        local["dist/MenubarPasswords.app/Contents/Info.plist"] = ReleaseSourceComparisonTests.sha("plist")
        XCTAssertEqual(ReleaseSource.compare(release: tree, local: local), .matches)
    }

    // 산출물 이름을 흉내 낸 소스 파일과, 디렉토리가 아닌 같은 이름의 파일은 빼지 않는다.
    func test_산출물과_이름만_비슷한_자리는_대조한다() {
        for path in ["distribution/x", "Sources/dist/x", ".builder", "Sources/.build/x", "dist", ".build"] {
            var local = tree
            local[path] = ReleaseSourceComparisonTests.sha("x")
            XCTAssertEqual(ReleaseSource.compare(release: tree, local: local), .extraLocalFile(path), path)
        }
    }

    private static func sha(_ text: String) -> String { ReleaseSource.blobSHA(Data(text.utf8)) }
}

/// 로컬 파일의 SHA 는 git 이 blob 에 붙이는 값("blob <크기>\0" + 내용의 SHA-1)과 같아야 트리와 비교된다.
final class ReleaseSourceBlobTests: XCTestCase {
    // 기댓값은 git hash-object 결과다.
    func test_git_blob_SHA와_같다() {
        XCTAssertEqual(ReleaseSource.blobSHA(Data()), "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391")
        XCTAssertEqual(ReleaseSource.blobSHA(Data("hello\n".utf8)), "ce013625030ba8dba906f756967f9e9ca394464a")
    }

    func test_로컬_디렉토리를_읽어_트리와_대조한다() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { try? FileManager.default.removeItem(atPath: root) }
        try write("hello\n", to: root + "/scripts/install.sh")
        try write("", to: root + "/VERSION")
        try write("binary", to: root + "/.build/release/MenubarPasswords")
        try write("plist", to: root + "/dist/MenubarPasswords.app/Contents/Info.plist")
        try FileManager.default.createSymbolicLink(atPath: root + "/link", withDestinationPath: "VERSION")

        let local = try ReleaseSource.localBlobs(root: root)

        XCTAssertEqual(local, [
            "scripts/install.sh": "ce013625030ba8dba906f756967f9e9ca394464a",
            "VERSION": "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391",
            "link": ReleaseSource.blobSHA(Data("VERSION".utf8)),
        ])
        XCTAssertEqual(ReleaseSource.compare(release: local, local: local), .matches)
    }

    private func write(_ text: String, to path: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    }
}

/// 트리 응답에서 blob 경로 · SHA 를 읽는다. 대조할 수 없는 응답은 실행하지 않는 쪽(nil)이다.
final class ReleaseSourceTreeTests: XCTestCase {
    private let blobSHA = "037da01928a66ae92aaaae85df53013af25385f6"

    func test_blob_경로와_SHA를_읽고_디렉토리는_건너뛴다() {
        let tree = ReleaseSource.parseTree(response(truncated: false, entries: [
            ["path": "scripts", "type": "tree", "sha": blobSHA],
            ["path": "scripts/install.sh", "type": "blob", "sha": blobSHA],
        ]))
        XCTAssertEqual(tree, ["scripts/install.sh": blobSHA])
    }

    func test_잘린_응답은_대조하지_않는다() {
        XCTAssertNil(ReleaseSource.parseTree(response(truncated: true, entries: [["path": "VERSION", "type": "blob", "sha": blobSHA]])))
    }

    func test_대조할_수_없는_모양이면_nil이다() {
        XCTAssertNil(ReleaseSource.parseTree(Data("not json".utf8)))
        XCTAssertNil(ReleaseSource.parseTree(Data(#"{"message":"Not Found"}"#.utf8)))
        XCTAssertNil(ReleaseSource.parseTree(response(truncated: false, entries: [])))
        XCTAssertNil(ReleaseSource.parseTree(response(truncated: false, entries: [["path": "sub", "type": "commit", "sha": blobSHA]])))
        XCTAssertNil(ReleaseSource.parseTree(response(truncated: false, entries: [["path": "VERSION", "type": "blob", "sha": "abc"]])))
    }

    private func response(truncated: Bool, entries: [[String: String]]) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["sha": blobSHA, "tree": entries, "truncated": truncated])) ?? Data()
    }
}

/// 태그는 설치본 경로의 플러그인 버전으로 정한다.
final class ReleaseSourceTagTests: XCTestCase {
    func test_설치본_경로의_플러그인_버전으로_트리_주소를_만든다() throws {
        let version = try XCTUnwrap(ReleaseSource.pluginVersion(
            sourcePath: "/Users/someone/.claude/plugins/cache/ops-agent/ops-agent/10.1.0/apps/menubar-passwords"))
        XCTAssertEqual(ReleaseSource.treeURL(version: version)?.absoluteString,
                       "https://api.github.com/repos/idean3885/claude-ops-agent/git/trees/v10.1.0:apps/menubar-passwords?recursive=1")
    }

    func test_버전_디렉토리가_아니면_태그를_정하지_않는다() {
        XCTAssertNil(ReleaseSource.pluginVersion(sourcePath: "/Users/someone/.claude/plugins/cache/ops-agent/ops-agent/abc123/apps/menubar-passwords"))
        XCTAssertNil(ReleaseSource.pluginVersion(sourcePath: "/Users/someone/.claude/plugins/cache/ops-agent/ops-agent/10.1.0"))
    }
}

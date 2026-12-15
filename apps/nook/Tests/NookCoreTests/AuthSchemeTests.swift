import XCTest
@testable import NookCore

/// 인증 방식 (ADR-0053 「도메인」 인증 방식, #1485). 이번 단계는 모델과 저장 검사만이다.
final class AuthSchemeTests: XCTestCase {
    private func apiItem(_ scheme: AuthScheme?) -> ItemDraft {
        var draft = ItemDraft(item: VaultItem(environment: "dev", name: "api", destination: .none, fields: [], inputOrder: [],
                                              authScheme: scheme))
        draft.addText("앱키", fixtureValue(1), purpose: .appKey)
        draft.addText("시크릿", fixtureValue(2), purpose: .secret)
        return draft
    }

    private let valid = AuthScheme(baseURL: "https://api.example.com/v1", placements: [
        .init(purpose: .appKey, location: .path, name: "appKey"),
        .init(purpose: .secret, location: .header, name: "X-Secret-Key"),
    ])

    // 상황: API 항목에 인증 방식(용도별 자리 · 기본 주소)을 저장하고 다시 연다.
    // 기대: 그대로 남고, 금고 본문에는 값이 아니라 용도만 있다. 인증 방식에 값이 실리면 값이 두 곳에 있어 회전이 어긋난다.
    func test_인증_방식은_용도로_값을_가리키고_금고에_그대로_남는다() throws {
        let draft = apiItem(valid)
        let contents = try vaultContents(draft)
        let decoded = try JSONDecoder().decode(VaultContents.self, from: try JSONEncoder().encode(contents))
        XCTAssertEqual(decoded.item(id: draft.item.id)?.authScheme, valid)
        let scheme = String(decoding: try JSONEncoder().encode(valid), as: UTF8.self)
        XCTAssertFalse(scheme.contains(fixtureValue(1)))
        XCTAssertFalse(scheme.contains(fixtureValue(2)))
        XCTAssertEqual(draft.item.credentialKind, .api)
    }

    // 상황: 잘못된 인증 방식을 저장하려 한다.
    // 기대: 저장하지 않는다. 기본 주소가 http(s) 절대 주소가 아니면 어디로 보낼지 정해지지 않고, 헤더 이름이 token 이 아니면
    // 요청이 깨지며, 같은 자리 · 이름이 둘이면 한 값이 다른 값을 덮고, 항목에 없는(또는 둘인) 용도는 넣을 값이 정해지지 않는다.
    func test_정해지지_않는_인증_방식은_저장하지_않는다() throws {
        func rejection(_ scheme: AuthScheme) -> AuthScheme.Rejection? {
            var contents = VaultContents()
            do {
                try contents.save(apiItem(scheme))
                return nil
            } catch {
                return error as? AuthScheme.Rejection
            }
        }
        let secret = AuthScheme.Placement(purpose: .secret, location: .header, name: "X-Secret-Key")
        XCTAssertNil(rejection(valid))
        XCTAssertEqual(rejection(AuthScheme(baseURL: "api.example.com", placements: [secret])), .invalidBaseURL)
        XCTAssertEqual(rejection(AuthScheme(baseURL: "ftp://api.example.com", placements: [secret])), .invalidBaseURL)
        XCTAssertEqual(rejection(AuthScheme(baseURL: "https://api.example.com", placements: [])), .noPlacements)
        XCTAssertEqual(rejection(AuthScheme(baseURL: "https://api.example.com",
                                            placements: [.init(purpose: .secret, location: .query, name: " ")])), .emptyName)
        XCTAssertEqual(rejection(AuthScheme(baseURL: "https://api.example.com",
                                            placements: [.init(purpose: .secret, location: .header, name: "X Secret")])), .invalidHeaderName)
        XCTAssertEqual(rejection(AuthScheme(baseURL: "https://api.example.com",
                                            placements: [secret, .init(purpose: .appKey, location: .header, name: "x-secret-key")])),
                       .duplicatePlacement)
        XCTAssertEqual(rejection(AuthScheme(baseURL: "https://api.example.com",
                                            placements: [.init(purpose: .password, location: .header, name: "Authorization")])),
                       .unknownPurpose)

        var twoSecrets = apiItem(AuthScheme(baseURL: "https://api.example.com", placements: [secret]))
        twoSecrets.addText("시크릿2", fixtureValue(3), purpose: .secret)
        var contents = VaultContents()
        XCTAssertThrowsError(try contents.save(twoSecrets)) { XCTAssertEqual($0 as? AuthScheme.Rejection, .ambiguousPurpose) }
    }

    // 인증 방식은 선택이다. 없는 항목(웹 로그인 · 아직 첫 호출 전인 API)은 그대로 저장된다.
    func test_인증_방식이_없는_항목은_그대로_저장된다() throws {
        XCTAssertNoThrow(try vaultContents(apiItem(nil)))
    }

    // 수정 화면은 인증 방식 · 다른 어댑터의 위임을 받지 않는다. 고쳐 저장해도 그대로 남아야 한다. 잃으면 화면에서 되살릴 길이 없다.
    func test_수정_화면으로_저장해도_인증_방식과_다른_어댑터_위임이_남는다() throws {
        var draft = apiItem(valid)
        var api = Delegation.default
        api.grantWrite(at: Date(timeIntervalSince1970: 1_800_000_000))
        draft.item.delegations[.api] = api
        var contents = try vaultContents(draft)
        var form = RegisterForm.replacing(draft.item, in: contents)
        form.memo = "메모"
        try contents.save(try form.build())
        let saved = try XCTUnwrap(contents.item(id: draft.item.id))
        XCTAssertEqual(saved.authScheme, valid)
        XCTAssertEqual(saved.delegations, [.api: api])
        XCTAssertEqual(saved.fields.map(\.purpose), [.appKey, .secret])
    }
}

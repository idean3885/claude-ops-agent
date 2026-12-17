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

    // MARK: Basic 인증 (#1529)

    private let basic = AuthScheme(baseURL: "https://ci.example.com", placements: [.basic(account: .account, password: .secret)])

    private func ciItem(_ scheme: AuthScheme?) -> ItemDraft {
        var draft = ItemDraft(item: VaultItem(environment: "dev", name: "ci", destination: .none, fields: [], inputOrder: [], authScheme: scheme))
        draft.addText("계정", "ci-user", isSecret: false, purpose: .account)
        draft.addText("토큰", fixtureValue(4), purpose: .secret)
        return draft
    }

    // 상황: 계정과 토큰이 따로 있는 항목에 Basic 인증을 저장하고 다시 연다.
    // 기대: 합친 값 없이 두 용도만 남는다. 편집 화면으로 열어 저장해도 그대로다.
    func test_Basic_은_두_용도만_저장하고_합친_값을_두지_않는다() throws {
        let draft = ciItem(basic)
        let contents = try vaultContents(draft)
        let stored = try JSONEncoder().encode(contents)
        XCTAssertEqual(try JSONDecoder().decode(VaultContents.self, from: stored).item(id: draft.item.id)?.authScheme, basic)
        XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains(Data("ci-user:\(fixtureValue(4))".utf8).base64EncodedString()))
        XCTAssertEqual(try RegisterForm.replacing(draft.item, in: contents).build().item.authScheme, basic)
        XCTAssertEqual(draft.item.credentialKind, .api, "에이전트 요청이 API 통신 어댑터로 간다")
    }

    // 상황: 이전 버전의 Nook 이 이 금고를 연다(롤백 · 다른 맥의 백업 복구).
    // 기대: 자리의 종류는 이전 버전이 아는 header 그대로다. 모르는 종류면 항목 하나 때문에 금고 전체를 읽지 못한다.
    func test_이전_버전이_아는_자리_종류로_저장한다() throws {
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(basic)) as? [String: Any])
        let place = try XCTUnwrap((json["placements"] as? [[String: Any]])?.first)
        XCTAssertEqual(place["location"] as? String, "header")
        XCTAssertEqual(place["name"] as? String, "Authorization")
        XCTAssertEqual(place["purpose"] as? String, "account")
        XCTAssertEqual(place["basicPassword"] as? String, "secret")
        let plain = try JSONEncoder().encode(valid)
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("basicPassword"), "쓰지 않으면 키가 없다")
    }

    // 정해지지 않거나 엉뚱한 자리의 Basic 은 저장하지 않는다.
    func test_잘못된_Basic_은_저장하지_않는다() throws {
        func rejection(_ placement: AuthScheme.Placement) -> AuthScheme.Rejection? {
            do {
                try AuthScheme(baseURL: "https://ci.example.com", placements: [placement]).validate(purposes: [.account, .secret])
                return nil
            } catch { return error as? AuthScheme.Rejection }
        }
        XCTAssertNil(rejection(.basic(account: .account, password: .secret)))
        XCTAssertEqual(rejection(.basic(account: .account, password: .account)), .invalidBasic)
        XCTAssertEqual(rejection(.basic(account: .account, password: .password)), .unknownPurpose)
        XCTAssertEqual(rejection(.init(purpose: .account, location: .query, name: "Authorization", basicPassword: .secret)), .invalidBasic)
        XCTAssertEqual(rejection(.init(purpose: .account, location: .header, name: "X-Auth", basicPassword: .secret)), .invalidBasic)
        XCTAssertEqual(rejection(.init(purpose: .account, location: .header, name: "Authorization", prefix: "Basic ", basicPassword: .secret)), .invalidBasic)
    }

    // 편집 화면에서 종류를 Basic 으로 바꾸면 이름을 묻지 않고 두 용도를 채우고, 돌아오면 Basic 의 흔적이 남지 않는다.
    func test_편집_화면에서_종류를_바꾼다() {
        var place = AuthScheme.Placement(purpose: .secret, location: .header, name: "X-Key", prefix: "Bearer ")
        place.change(to: .basic, purposes: [.account, .secret])
        XCTAssertEqual(place, .basic(account: .account, password: .secret))
        XCTAssertEqual(place.kind, .basic)
        place.change(to: .query, purposes: [.account, .secret])
        XCTAssertEqual(place, .init(purpose: .account, location: .query, name: ""))
        place.name = "key"
        place.change(to: .header, purposes: [.account, .secret])
        XCTAssertEqual(place.name, "key", "Basic 이 아니던 이름은 지킨다")
    }

    // 확인 문구에는 어떤 값이 어떻게 쓰이는지만 있다.
    func test_Basic_저장_확인_문구() {
        XCTAssertEqual(AuthSchemePrompt.reason(item: "dev/ci", scheme: basic),
                       "이 인증 방식을 저장할까요: dev/ci · https://ci.example.com · 계정 · 시크릿 → Basic 인증")
    }

    // 에이전트가 예시를 그대로 옮겨 쓰므로, 예시의 Basic 자리는 앱이 받아들이는 모양이어야 한다.
    func test_에이전트_예시의_Basic_자리를_앱이_받는다() throws {
        let line = try XCTUnwrap(AgentCommandLine.authSchemeExample.split(separator: "\n").first { $0.contains("Basic") })
        let json = String(line[try XCTUnwrap(line.firstIndex(of: "{"))...])
        XCTAssertEqual(try JSONDecoder().decode(AuthScheme.Placement.self, from: Data(json.utf8)), .basic(account: .account, password: .secret))
    }
}

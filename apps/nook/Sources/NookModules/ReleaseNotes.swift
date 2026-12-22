import Foundation

/// 업데이트 뒤 처음 한 번 보이는 바뀐 점 (#1552). 원천은 앱에 넣은 CHANGELOG.md 의 지금 버전 절이다.
/// 절은 제품(### Nook · Secrets · Capture) 아래 분류(#### 기능 추가 및 개선 · 버그 수정)로 나뉜다.
/// 제품 · 분류가 없던 이전 형식의 줄은 이름 없는 제품의 기능 쪽에 둔다.
public struct ReleaseNotes: Equatable {
    public struct Product: Equatable {
        /// 제품 이름. 이전 형식이면 빈 문자열이다.
        public let name: String
        public var features: [String]
        public var fixes: [String]
    }

    public let version: String
    public let products: [Product]

    public static let changelogURL = URL(string: "https://github.com/idean3885/claude-ops-agent/blob/main/apps/nook/CHANGELOG.md")!
    static let fixHeading = "#### 버그 수정"
    /// 셸과 공통 부분의 제품 이름. 그 뒤 제품은 모듈 이름(Module.all)이다. bump.sh 의 PRODUCTS 와 같다.
    public static let shellProduct = "Nook"

    /// 그 버전의 절이 없거나 비었으면 nil 이다.
    public static func parse(_ changelog: String, version: String) -> ReleaseNotes? {
        var inside = false
        var fixing = false
        var products: [Product] = []
        for line in changelog.components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                if inside { break }
                inside = line == "## \(version)" || line.hasPrefix("## \(version) ")
                continue
            }
            guard inside else { continue }
            if line.hasPrefix("#### ") {
                fixing = line.trimmingCharacters(in: .whitespaces) == fixHeading
            } else if line.hasPrefix("### ") {
                products.append(Product(name: String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces), features: [], fixes: []))
                fixing = false
            } else if line.hasPrefix("- ") {
                if products.isEmpty { products.append(Product(name: "", features: [], fixes: [])) }
                let item = text(of: String(line.dropFirst(2)))
                if fixing { products[products.count - 1].fixes.append(item) } else { products[products.count - 1].features.append(item) }
            }
        }
        products.removeAll { $0.features.isEmpty && $0.fixes.isEmpty }
        guard !products.isEmpty else { return nil }
        return ReleaseNotes(version: version, products: products)
    }

    /// 줄 끝의 이슈 링크 「 ([#123](주소))」를 걷는다. 말풍선에는 문장만 보인다.
    private static func text(of item: String) -> String {
        guard let range = item.range(of: #"\s*\(\[#\d+\]\([^)]*\)\)\s*$"#, options: .regularExpression) else { return item }
        return String(item[..<range.lowerBound])
    }
}

/// 바뀐 점을 띄울지 (#1552). 버전마다 한 번, 확인을 누를 때까지 보인다.
public enum ReleaseNotesGate {
    public enum Decision: Equatable {
        /// 띄운다.
        case show
        /// 새로 설치한 것이라 띄우지 않고 이 버전을 본 것으로 적는다.
        case markSeen
        case none
    }

    /// seen: 확인을 누른 마지막 버전. usedBefore: 이 맥에서 이전 버전을 쓴 흔적이 있는가(기록이 생기기 전 버전에서 올라온 경우).
    public static func decide(seen: String?, current: String, usedBefore: Bool) -> Decision {
        if seen == current { return .none }
        if seen == nil && !usedBefore { return .markSeen }
        return .show
    }
}

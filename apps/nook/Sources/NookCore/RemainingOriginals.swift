import Foundation

/// 원본이 아직 디스크에 남아 있는 파일 키 하나 (#1479). 고른 원본 파일의 경로와 그 키를 가리키는 항목 · 칸 이름이다.
/// 값은 담지 않는다. 경로는 이 맥에서만 뜻이 있어 금고(백업 사본 · 다른 기기 복구로 옮겨 간다)가 아니라 앱 로컬 파일에 둔다.
public struct RemainingOriginal: Equatable, Codable {
    public let itemID: UUID
    public let fieldName: String
    /// 표시용 원래 파일 이름.
    public let fileName: String
    public let path: String

    public init(itemID: UUID, fieldName: String, fileName: String, path: String) {
        self.itemID = itemID
        self.fieldName = fieldName
        self.fileName = fileName
        self.path = path
    }

    /// 수정 화면에서 칸 이름을 바꾸면 기억도 새 이름을 따른다.
    func renamed(to newName: String) -> RemainingOriginal {
        RemainingOriginal(itemID: itemID, fieldName: newName, fileName: fileName, path: path)
    }
}

/// 「원본 남음」 기억 (#1479). 원본 파일을 지울지는 저장 직후가 아니라 그 파일 키로 에이전트 요청(`nook secrets connect`)이 처음 성공(종료 코드 0)한 뒤 묻는다.
/// 저장만으로는 그 키가 실제로 동작하는지 모른다. 동작을 보기 전에 원본을 지우면 잘못 담긴 키를 되돌릴 길이 없다.
///
/// 파일은 `~/Library/Application Support/Nook/remaining-originals.json` 이고 경로 · 파일 이름 · 칸 이름만 담는다.
/// 지우거나 사람이 「남기기」를 고르면 그 기억을 지워 다시 묻지 않는다. 실패 · 거부 · 중단이면 기억이 그대로 남는다.
public final class RemainingOriginals {
    /// 사람의 선택. 기본은 남기기다.
    public enum Decision: Equatable {
        case keep
        case remove
    }

    public enum Outcome: Equatable {
        case kept
        case removed
        /// 원본이 없거나 금고의 값과 다른 바이트여서 지우지 않았다. 금고에 없는 내용을 지우게 된다.
        case changed
    }

    /// 성공한 실행에 쓰인 「원본 남음」 파일 키 하나. 금고 값(실행에 쓴 바이트)을 함께 들고 지우기 전에 원본과 대조한다.
    public struct Offer: Equatable {
        public let original: RemainingOriginal
        let expected: Data
    }

    public let url: URL

    public init(url: URL = RemainingOriginals.fileURL) {
        self.url = url
    }

    public static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Nook/remaining-originals.json")
    }

    /// 파일이 없거나 읽지 못하면 비어 있다. 비어 있으면 묻지 않고 원본도 지우지 않는다.
    public func all() -> [RemainingOriginal] {
        guard let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([RemainingOriginal].self, from: data) else { return [] }
        return entries
    }

    public func entries(itemID: UUID) -> [RemainingOriginal] {
        all().filter { $0.itemID == itemID }
    }

    /// 항목을 저장한 뒤: 그 항목의 기억을 이번 저장의 것(RegisterForm.remainingOriginals(stored:))으로 바꿔 끼운다.
    public func replace(itemID: UUID, with entries: [RemainingOriginal]) throws {
        try write(all().filter { $0.itemID != itemID } + entries.filter { $0.itemID == itemID })
    }

    /// 항목을 지우면 그 항목의 기억도 지운다.
    public func forget(itemID: UUID) throws {
        let current = all()
        guard current.contains(where: { $0.itemID == itemID }) else { return }
        try write(current.filter { $0.itemID != itemID })
    }

    /// 지웠거나 남기기를 고른 기억. 다시 묻지 않는다.
    public func forget(_ originals: [RemainingOriginal]) throws {
        try write(all().filter { !originals.contains($0) })
    }

    /// 성공한 실행 뒤 물을 것: 그 항목의 기억 중 실행에 쓰인 파일 키(같은 이름의 파일 키 칸)가 있는 것.
    /// 실행 성공 여부는 부르는 쪽(AgentService)이 본다. 실패 · 거부 · 중단이면 부르지 않는다.
    /// fields 는 그 실행에 쓴 칸과 값이다.
    public func offers(afterRunOf item: VaultItem, fields: [ResolvedField]) -> [Offer] {
        entries(itemID: item.id).compactMap { original in
            guard let field = fields.first(where: { $0.name == original.fieldName }), field.isFile,
                  let contents = field.fileContents else { return nil }
            return Offer(original: original, expected: contents)
        }
    }

    /// 사람이 「지우기」를 고른 때만 그 경로 하나를 지운다. 지우기 전에 원본이 실행에 쓴 금고 값과 같은 바이트인지 본다.
    /// 휴지통으로 옮기지 않는다. 휴지통에 두면 비울 때까지 평문 키가 디스크에 남는다.
    public static func apply(_ decision: Decision, to offer: Offer, remove: (URL) throws -> Void) throws -> Outcome {
        guard decision == .remove else { return .kept }
        let source = URL(fileURLWithPath: offer.original.path)
        guard let current = try? Data(contentsOf: source), current == offer.expected else { return .changed }
        try remove(source)
        return .removed
    }

    private func write(_ entries: [RemainingOriginal]) throws {
        try VaultFile.writeAtomically(try JSONEncoder().encode(entries), to: url)
    }
}

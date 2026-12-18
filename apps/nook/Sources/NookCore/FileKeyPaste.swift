import Foundation

/// 파일 키를 클립보드로 넣고 꺼낼 때의 글 모양 (#1544).
/// 키 파일 없이 암호 관리 도구에만 있는 PEM 을 등록하고, Nook 을 모르는 스크립트의 키 입력 프롬프트에 붙여 넣는다.
public enum FileKeyPaste {
    /// 붙여 넣은 글에서 PEM 블록(-----BEGIN … ----- 부터 같은 이름의 -----END … ----- 까지) 하나를 꺼낸 내용 바이트.
    /// 블록 앞뒤의 메모 줄(호스트 · 계정 등)은 버린다. 줄 끝은 LF 로 맞추고 줄마다 앞뒤 공백을 걷고, 마지막 줄 뒤에 줄바꿈을 둔다.
    /// 블록이 없거나 둘 이상이면 nil 이다. 어느 블록이 키인지 고르지 않는다.
    public static func extract(_ text: String) -> Data? {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        var blocks: [[String]] = []
        var current: [String]?
        var label = ""
        for line in lines {
            if current == nil, let begun = Self.label(of: line, marker: "BEGIN") {
                current = [line]
                label = begun
            } else if current != nil {
                current!.append(line)
                if Self.label(of: line, marker: "END") == label {
                    blocks.append(current!)
                    current = nil
                }
            }
        }
        guard blocks.count == 1, let block = blocks.first, block.count > 2 else { return nil }
        return Data((block.joined(separator: "\n") + "\n").utf8)
    }

    /// 파일 키 내용(금고 값, 내용 바이트의 base64)을 붙여 넣을 글로. UTF-8 글이 아니면(바이너리 키) nil 이다.
    /// 마지막 줄 뒤에 줄바꿈이 없으면 붙인다. 줄 단위로 읽는 프롬프트는 마지막 줄바꿈이 와야 END 줄을 받는다.
    public static func pasteText(base64 value: String) -> String? {
        guard let data = Data(base64Encoded: value), let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        return text.hasSuffix("\n") ? text : text + "\n"
    }

    /// `-----BEGIN RSA PRIVATE KEY-----` 의 `RSA PRIVATE KEY`. 표지 줄이 아니면 nil 이다.
    private static func label(of line: String, marker: String) -> String? {
        let head = "-----\(marker) ", tail = "-----"
        guard line.hasPrefix(head), line.hasSuffix(tail), line.count > head.count + tail.count else { return nil }
        return String(line.dropFirst(head.count).dropLast(tail.count))
    }
}

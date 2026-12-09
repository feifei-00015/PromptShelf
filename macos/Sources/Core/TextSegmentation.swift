import Foundation

/// 伪代码行：对照视图用来对齐的最小单位。
/// `block` 是原始换行块（段落/标题/列表项/表格行），同一段落的多个句子共享一个 block。
enum PseudoLineKind: String, Hashable {
    case text, heading, list, table, code, fence
}

struct PseudoLine: Identifiable, Equatable {
    let id: Int
    let block: Int
    let kind: PseudoLineKind
    let text: String
}

/// 纯规则切行：不调用 NLP、不依赖界面。
/// 1. 按换行切块；
/// 2. 段落内部按 。！？!? 切句；
/// 3. 标题、列表项、表格行、代码行原子化；
/// 4. 【...】、反引号代码、URL 内部不切。
enum TextSegmentation {
    private enum LineClass {
        case blank, fence, code, heading, list, table, text
    }

    private static let sentenceEnd: Set<Character> = ["。", "！", "？", "!", "?"]
    private static let closing: Set<Character> = ["”", "’", "」", "』", "）", "】", "》", "〉"]
    private static let urlPrefixes: [[Character]] = [Array("http://"), Array("https://")]
    private static let abbreviations = ["e.g", "i.e", "mr", "mrs", "dr", "vs", "etc"]

    static func split(_ text: String) -> [PseudoLine] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var result: [PseudoLine] = []
        var block = 0
        var lineID = 0
        var inFence = false

        for raw in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let kind = classify(trimmed, inFence: inFence)
            if kind == .fence { inFence.toggle() }
            guard kind != .blank else { continue }

            block += 1
            switch kind {
            case .fence:
                lineID += 1
                result.append(PseudoLine(id: lineID, block: block, kind: .fence, text: trimmed))
            case .code:
                lineID += 1
                result.append(PseudoLine(id: lineID, block: block, kind: .code, text: line))
            case .heading:
                lineID += 1
                result.append(PseudoLine(id: lineID, block: block, kind: .heading, text: trimmed))
            case .list:
                lineID += 1
                result.append(PseudoLine(id: lineID, block: block, kind: .list, text: trimmed))
            case .table:
                lineID += 1
                result.append(PseudoLine(id: lineID, block: block, kind: .table, text: trimmed))
            case .text:
                for sentence in splitSentences(line) {
                    lineID += 1
                    result.append(PseudoLine(id: lineID, block: block, kind: .text, text: sentence))
                }
            case .blank:
                break
            }
        }
        return result
    }

    private static func classify(_ trimmed: String, inFence: Bool) -> LineClass {
        if trimmed.hasPrefix("```") { return .fence }
        if inFence { return .code }
        if trimmed.isEmpty { return .blank }
        if isHeading(trimmed) { return .heading }
        if trimmed.hasPrefix("|") { return .table }
        if isList(trimmed) { return .list }
        return .text
    }

    private static func isHeading(_ s: String) -> Bool {
        let chars = Array(s)
        var count = 0
        while count < chars.count && chars[count] == "#" { count += 1 }
        guard (1...6).contains(count), count < chars.count else { return false }
        return chars[count] == " " || chars[count] == "\t"
    }

    private static func isList(_ s: String) -> Bool {
        for prefix in ["- ", "* ", "+ "] where s.hasPrefix(prefix) { return true }
        let chars = Array(s)
        var i = 0
        while i < chars.count && chars[i].isNumber { i += 1 }
        guard i > 0, i < chars.count else { return false }
        guard chars[i] == "." || chars[i] == ")" else { return false }
        i += 1
        guard i < chars.count else { return true }
        return chars[i] == " " || chars[i] == "\t"
    }

    private static func splitSentences(_ line: String) -> [String] {
        let chars = Array(line)
        var result: [String] = []
        var buffer: [Character] = []
        var i = 0

        func flush() {
            let sentence = String(buffer).trimmingCharacters(in: .whitespaces)
            if !sentence.isEmpty { result.append(sentence) }
            buffer.removeAll(keepingCapacity: true)
        }

        while i < chars.count {
            let c = chars[i]

            if c == "【" {
                var j = i + 1
                while j < chars.count && chars[j] != "】" { j += 1 }
                if j < chars.count { j += 1 }
                buffer.append(contentsOf: chars[i..<j])
                i = j
                continue
            }

            if c == "`" {
                var j = i + 1
                while j < chars.count && chars[j] != "`" { j += 1 }
                if j < chars.count { j += 1 }
                buffer.append(contentsOf: chars[i..<j])
                i = j
                continue
            }

            if startsURL(chars, at: i) {
                var j = i
                while j < chars.count,
                      !chars[j].isWhitespace,
                      !"。！？，、；：）】".contains(chars[j]) { j += 1 }
                buffer.append(contentsOf: chars[i..<j])
                i = j
                continue
            }

            if sentenceEnd.contains(c) || (c == "." && dotIsEnd(chars, at: i)) {
                buffer.append(c)
                i += 1
                while i < chars.count && sentenceEnd.contains(chars[i]) {
                    buffer.append(chars[i]); i += 1
                }
                while i < chars.count && closing.contains(chars[i]) {
                    buffer.append(chars[i]); i += 1
                }
                flush()
                continue
            }

            buffer.append(c)
            i += 1
        }
        flush()
        return result.isEmpty ? [line.trimmingCharacters(in: .whitespaces)] : result
    }

    private static func startsURL(_ chars: [Character], at index: Int) -> Bool {
        for prefix in urlPrefixes {
            if index + prefix.count <= chars.count,
               Array(chars[index..<(index + prefix.count)]) == prefix { return true }
        }
        return false
    }

    private static func dotIsEnd(_ chars: [Character], at index: Int) -> Bool {
        if index + 1 < chars.count,
           !chars[index + 1].isWhitespace,
           !closing.contains(chars[index + 1]) { return false }
        if index > 0 && chars[index - 1].isNumber { return false }
        let start = max(0, index - 4)
        let before = String(chars[start..<index]).lowercased()
        for abbreviation in abbreviations where before.hasSuffix(abbreviation) { return false }
        return true
    }
}

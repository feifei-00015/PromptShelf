import Foundation

enum CompareStatus: String, Hashable {
    case same = "="
    case modified = "~"
    case format = "±"
    case rewrite = "⇄"
    case deleted = "−"
    case inserted = "+"

    var label: String {
        switch self {
        case .same: "相同"
        case .modified: "小改"
        case .format: "标题"
        case .rewrite: "改写"
        case .deleted: "删除"
        case .inserted: "新增"
        }
    }
}

enum TextSegmentKind: Hashable {
    case equal, deletion, insertion
}

struct TextSegment: Equatable {
    let text: String
    let kind: TextSegmentKind
}

struct CompareLine: Identifiable, Equatable {
    let id: String
    let block: Int
    let kind: PseudoLineKind
    let marker: String
    let segments: [TextSegment]
    let trailing: String

    var body: String { segments.map(\.text).joined() }
    var fullText: String { marker + body + trailing }
}

struct CompareRow: Identifiable, Equatable {
    let id: Int
    let status: CompareStatus
    let old: [CompareLine]
    let new: [CompareLine]
}

struct CompareResult: Equatable {
    let rows: [CompareRow]
    let oldLineCount: Int
    let newLineCount: Int
    let complete: Bool
}

/// 规则切行后的左右对照。
/// 先按行相似度做序列对齐，连续未匹配行合并成改写块；标题对和改动密度单独处理。
enum TextDiff {
    private struct DiffLine {
        let id: String
        let block: Int
        let kind: PseudoLineKind
        let text: String
    }

    private struct RawRow {
        let status: CompareStatus
        let old: [DiffLine]
        let new: [DiffLine]
        let sim: Double?
        let plain: Bool
    }

    private enum Trace: UInt8 {
        case match, delete, insert
    }

    private struct SegmentStats {
        let hunks: Int
        let changed: Int
        let equal: Int
        let ratio: Double
    }

    static func compare(old: String, new: String) -> CompareResult {
        let oldPseudo = TextSegmentation.split(old)
        let newPseudo = TextSegmentation.split(new)
        let oldLines = oldPseudo.enumerated().map { index, line in
            DiffLine(id: String(format: "A%02d", index + 1), block: line.block, kind: line.kind, text: line.text)
        }
        let newLines = newPseudo.enumerated().map { index, line in
            DiffLine(id: String(format: "B%02d", index + 1), block: line.block, kind: line.kind, text: line.text)
        }

        let rawRows = postProcess(align(oldLines, newLines))
        let rows = rawRows.enumerated().map { index, row in
            makeRow(index: index + 1, raw: row)
        }

        let oldIDs = rows.flatMap { $0.old.map(\.id) }
        let newIDs = rows.flatMap { $0.new.map(\.id) }
        let complete = Set(oldIDs).count == oldIDs.count
            && Set(newIDs).count == newIDs.count
            && Set(oldIDs) == Set(oldLines.map(\.id))
            && Set(newIDs) == Set(newLines.map(\.id))

        return CompareResult(rows: rows, oldLineCount: oldLines.count,
                             newLineCount: newLines.count, complete: complete)
    }

    // MARK: - 序列对齐

    private static func align(_ a: [DiffLine], _ b: [DiffLine]) -> [RawRow] {
        // 逐格算字符级 LCS 的复杂度是 O(m·n·L²)：几百行就会卡住主线程。
        if a.count * b.count <= 40_000 { return dpAlign(a, b) }
        return anchoredAlign(a, b)
    }

    private static func dpAlign(_ a: [DiffLine], _ b: [DiffLine]) -> [RawRow] {
        let threshold = 0.45
        let m = a.count, n = b.count
        let normsA = a.map(norm)
        let normsB = b.map(norm)
        var dp = Array(repeating: Array(repeating: 0.0, count: n + 1), count: m + 1)
        var trace = Array(repeating: Array(repeating: Trace.insert, count: n + 1), count: m + 1)
        if m > 0 {
            for i in 1...m { trace[i][0] = .delete }
        }
        if n > 0 {
            for j in 1...n { trace[0][j] = .insert }
        }

        if m > 0 && n > 0 {
            let inf = -1e15
            for i in 1...m {
                for j in 1...n {
                    let s = similarity(a[i - 1], normsA[i - 1], b[j - 1], normsB[j - 1])
                    let match = s >= threshold ? dp[i - 1][j - 1] + (s - threshold) : inf
                    let delete = dp[i - 1][j]
                    let insert = dp[i][j - 1]
                    if match >= delete - 1e-9 && match >= insert - 1e-9 {
                        dp[i][j] = match
                        trace[i][j] = .match
                    } else if delete >= insert - 1e-9 {
                        dp[i][j] = delete
                        trace[i][j] = .delete
                    } else {
                        dp[i][j] = insert
                        trace[i][j] = .insert
                    }
                }
            }
        }

        var ops: [(Trace, DiffLine?, DiffLine?)] = []
        var i = m, j = n
        while i > 0 || j > 0 {
            switch trace[i][j] {
            case .match:
                ops.append((.match, a[i - 1], b[j - 1])); i -= 1; j -= 1
            case .delete:
                ops.append((.delete, a[i - 1], nil)); i -= 1
            case .insert:
                ops.append((.insert, nil, b[j - 1])); j -= 1
            }
        }
        ops.reverse()

        var rows: [RawRow] = []
        var pendingOld: [DiffLine] = []
        var pendingNew: [DiffLine] = []

        func flush() {
            guard !pendingOld.isEmpty || !pendingNew.isEmpty else { return }
            if !pendingOld.isEmpty && !pendingNew.isEmpty {
                rows.append(RawRow(status: .rewrite, old: pendingOld, new: pendingNew, sim: nil, plain: false))
            } else if !pendingOld.isEmpty {
                rows.append(RawRow(status: .deleted, old: pendingOld, new: [], sim: nil, plain: false))
            } else {
                rows.append(RawRow(status: .inserted, old: [], new: pendingNew, sim: nil, plain: false))
            }
            pendingOld.removeAll()
            pendingNew.removeAll()
        }

        for (tag, old, new) in ops {
            switch tag {
            case .match:
                flush()
                let oldLine = old!
                let newLine = new!
                let oldNorm = norm(oldLine)
                let newNorm = norm(newLine)
                let same = oldNorm == newNorm
                rows.append(RawRow(status: same ? .same : .modified,
                                   old: [oldLine], new: [newLine],
                                   sim: similarity(oldLine, oldNorm, newLine, newNorm), plain: false))
            case .delete:
                pendingOld.append(old!)
            case .insert:
                pendingNew.append(new!)
            }
        }
        flush()
        return rows
    }

    /// 大文本：先用「只出现一次且两边都相同」的行当锚点，把问题切成小段；
    /// 段内继续走 O(m·n) 的精确对照，段太大就按位置配对兜底。
    /// 这样几百行的提示词既不会卡死，也不会退化成「整篇都改了」。
    private static func anchoredAlign(_ a: [DiffLine], _ b: [DiffLine]) -> [RawRow] {
        let anchors = uniqueLineAnchors(a, b)
        var rows: [RawRow] = []
        var oldIndex = 0
        var newIndex = 0
        for (i, j) in anchors {
            rows += gapRows(Array(a[oldIndex..<i]), Array(b[newIndex..<j]))
            rows.append(RawRow(status: .same, old: [a[i]], new: [b[j]], sim: 1, plain: false))
            oldIndex = i + 1
            newIndex = j + 1
        }
        rows += gapRows(Array(a[oldIndex...]), Array(b[newIndex...]))
        return rows
    }

    /// 在两边各只出现一次的行里找单调递增的锚点对（patience diff 的做法）。
    private static func uniqueLineAnchors(_ a: [DiffLine], _ b: [DiffLine]) -> [(Int, Int)] {
        var countA: [String: Int] = [:]
        for line in a { countA[norm(line), default: 0] += 1 }
        var indexB: [String: Int] = [:]
        for (j, line) in b.enumerated() {
            let key = norm(line)
            indexB[key] = indexB[key] == nil ? j : -1
        }
        var candidates: [(Int, Int)] = []
        for (i, line) in a.enumerated() where countA[norm(line)] == 1 {
            let key = norm(line)
            if let j = indexB[key], j >= 0 { candidates.append((i, j)) }
        }
        guard !candidates.isEmpty else { return [] }

        // 对 j 求最长递增子序列，保证锚点在两边都单调。
        var tails: [Int] = []
        var tailIndices: [Int] = []
        var previous = Array(repeating: -1, count: candidates.count)
        for (k, candidate) in candidates.enumerated() {
            var low = 0, high = tails.count
            while low < high {
                let mid = (low + high) / 2
                if tails[mid] < candidate.1 { low = mid + 1 } else { high = mid }
            }
            if low == tails.count {
                tails.append(candidate.1)
                tailIndices.append(k)
            } else {
                tails[low] = candidate.1
                tailIndices[low] = k
            }
            previous[k] = low > 0 ? tailIndices[low - 1] : -1
        }
        var result: [(Int, Int)] = []
        var cursor = tailIndices.last ?? -1
        while cursor >= 0 {
            result.append(candidates[cursor])
            cursor = previous[cursor]
        }
        return result.reversed()
    }

    /// 两段之间的对照：小段走精确算法，大段按位置配对（多出来的算删除 / 插入）。
    private static func gapRows(_ old: [DiffLine], _ new: [DiffLine]) -> [RawRow] {
        if old.isEmpty {
            return new.isEmpty ? [] : [RawRow(status: .inserted, old: [], new: new, sim: nil, plain: false)]
        }
        if new.isEmpty {
            return [RawRow(status: .deleted, old: old, new: [], sim: nil, plain: false)]
        }
        if old.count * new.count <= 40_000 { return dpAlign(old, new) }

        var rows: [RawRow] = []
        let common = min(old.count, new.count)
        for k in 0..<common {
            let oldLine = old[k], newLine = new[k]
            let oldNorm = norm(oldLine), newNorm = norm(newLine)
            let same = oldNorm == newNorm
            rows.append(RawRow(status: same ? .same : .modified, old: [oldLine], new: [newLine],
                               sim: similarity(oldLine, oldNorm, newLine, newNorm), plain: false))
        }
        if old.count > common {
            rows.append(RawRow(status: .deleted, old: Array(old.dropFirst(common)), new: [], sim: nil, plain: false))
        }
        if new.count > common {
            rows.append(RawRow(status: .inserted, old: [], new: Array(new.dropFirst(common)), sim: nil, plain: false))
        }
        return rows
    }

    // MARK: - 标题对与降噪

    private static func postProcess(_ rows: [RawRow]) -> [RawRow] {
        var peeled: [RawRow] = []
        for row in rows {
            if row.status == .rewrite, let firstOld = row.old.first, let firstNew = row.new.first {
                if row.old.count == 1, row.new.count == 1, isHeadingPair(firstOld, firstNew) {
                    peeled.append(RawRow(status: .format, old: row.old, new: row.new,
                                         sim: similarity(firstOld, firstNew), plain: false))
                    continue
                }
                if let lastOld = row.old.last, let lastNew = row.new.last, isHeadingPair(lastOld, lastNew) {
                    let restOld = Array(row.old.dropLast())
                    let restNew = Array(row.new.dropLast())
                    if !restOld.isEmpty || !restNew.isEmpty {
                        let status: CompareStatus = !restOld.isEmpty && !restNew.isEmpty
                            ? .rewrite : (restOld.isEmpty ? .inserted : .deleted)
                        peeled.append(RawRow(status: status, old: restOld, new: restNew, sim: nil, plain: false))
                    }
                    peeled.append(RawRow(status: .format, old: [lastOld], new: [lastNew],
                                         sim: similarity(lastOld, lastNew), plain: false))
                    continue
                }
            }
            peeled.append(row)
        }

        return peeled.map { row in
            guard row.old.count == 1, row.new.count == 1 else { return row }
            let oldLine = row.old[0], newLine = row.new[0]
            let (_, oldBody, _) = splitMarkers(oldLine.text, kind: oldLine.kind)
            let (_, newBody, _) = splitMarkers(newLine.text, kind: newLine.kind)
            let (oldSegments, newSegments) = characterSegments(oldBody, newBody)
            let stats = segmentStats(oldSegments: oldSegments, newSegments: newSegments,
                                     oldLength: oldBody.count, newLength: newBody.count)

            if row.status == .modified {
                let maxLength = max(oldBody.count, newBody.count)
                if stats.hunks > 4 || (stats.hunks >= 2 && stats.changed > Int(Double(maxLength) * 0.65)) {
                    return RawRow(status: .rewrite, old: row.old, new: row.new, sim: row.sim, plain: true)
                }
            }
            if row.status == .format, stats.ratio < 0.25 {
                return RawRow(status: .format, old: row.old, new: row.new, sim: row.sim, plain: true)
            }
            return row
        }
    }

    private static func isHeadingPair(_ old: DiffLine, _ new: DiffLine) -> Bool {
        guard new.kind == .heading else { return false }
        if old.kind == .heading { return true }
        guard old.kind == .text else { return false }
        let text = old.text.trimmingCharacters(in: .whitespaces)
        return (text.hasSuffix("：") || text.hasSuffix(":")) && text.count <= 20
    }

    // MARK: - 输出行

    private static func makeRow(index: Int, raw: RawRow) -> CompareRow {
        let old = raw.old.map { makeLine($0, status: raw.status, plain: raw.plain, oldSide: true, pair: raw) }
        let new = raw.new.map { makeLine($0, status: raw.status, plain: raw.plain, oldSide: false, pair: raw) }
        return CompareRow(id: index, status: raw.status, old: old, new: new)
    }

    private static func makeLine(_ line: DiffLine, status: CompareStatus, plain: Bool,
                                 oldSide: Bool, pair: RawRow) -> CompareLine {
        let (marker, body, trailing) = splitMarkers(line.text, kind: line.kind)
        let canHighlight = !plain
            && (status == .modified || status == .format)
            && pair.old.count == 1 && pair.new.count == 1

        if canHighlight {
            let (oldMarker, oldBody, oldTrailing) = splitMarkers(pair.old[0].text, kind: pair.old[0].kind)
            let (newMarker, newBody, newTrailing) = splitMarkers(pair.new[0].text, kind: pair.new[0].kind)
            let (oldSegments, newSegments) = characterSegments(oldBody, newBody)
            if oldSide {
                return CompareLine(id: line.id, block: line.block, kind: line.kind,
                                   marker: oldMarker, segments: oldSegments, trailing: oldTrailing)
            } else {
                return CompareLine(id: line.id, block: line.block, kind: line.kind,
                                   marker: newMarker, segments: newSegments, trailing: newTrailing)
            }
        }

        return CompareLine(id: line.id, block: line.block, kind: line.kind,
                           marker: marker,
                           segments: [TextSegment(text: body, kind: .equal)],
                           trailing: trailing)
    }

    // MARK: - 字符级 diff

    private static func characterSegments(_ old: String, _ new: String) -> ([TextSegment], [TextSegment]) {
        let a = Array(old), b = Array(new)
        if a.isEmpty && b.isEmpty { return ([], []) }
        if a.isEmpty { return ([], [TextSegment(text: new, kind: .insertion)]) }
        if b.isEmpty { return ([TextSegment(text: old, kind: .deletion)], []) }

        // 提示词通常很短；超长文本退化为整段，避免二次方内存。
        guard a.count * b.count <= 2_000_000 else {
            return ([TextSegment(text: old, kind: .equal)], [TextSegment(text: new, kind: .equal)])
        }

        var dp = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 1...a.count {
            for j in 1...b.count {
                if a[i - 1] == b[j - 1] {
                    dp[i][j] = dp[i - 1][j - 1] + 1
                } else {
                    dp[i][j] = max(dp[i - 1][j], dp[i][j - 1])
                }
            }
        }

        var ops: [(Character?, Character?)] = []
        var i = a.count, j = b.count
        while i > 0 || j > 0 {
            if i > 0, j > 0, a[i - 1] == b[j - 1] {
                ops.append((a[i - 1], b[j - 1])); i -= 1; j -= 1
            } else if j > 0, i == 0 || dp[i][j - 1] >= dp[i - 1][j] {
                ops.append((nil, b[j - 1])); j -= 1
            } else if i > 0 {
                ops.append((a[i - 1], nil)); i -= 1
            } else {
                break
            }
        }
        ops.reverse()

        var oldSegments: [TextSegment] = []
        var newSegments: [TextSegment] = []
        for (oldChar, newChar) in ops {
            if let oldChar, let newChar {
                append(&oldSegments, String(oldChar), .equal)
                append(&newSegments, String(newChar), .equal)
            } else if let oldChar {
                append(&oldSegments, String(oldChar), .deletion)
            } else if let newChar {
                append(&newSegments, String(newChar), .insertion)
            }
        }
        return (oldSegments, newSegments)
    }

    private static func append(_ segments: inout [TextSegment], _ text: String, _ kind: TextSegmentKind) {
        if let last = segments.last, last.kind == kind {
            segments[segments.count - 1] = TextSegment(text: last.text + text, kind: kind)
        } else {
            segments.append(TextSegment(text: text, kind: kind))
        }
    }

    private static func segmentStats(oldSegments: [TextSegment], newSegments: [TextSegment],
                                     oldLength: Int, newLength: Int) -> SegmentStats {
        let oldHunks = hunkCount(oldSegments)
        let hunks = oldHunks > 0 ? oldHunks : hunkCount(newSegments)
        let changed = oldSegments.filter { $0.kind != .equal }.reduce(0) { $0 + $1.text.count }
            + newSegments.filter { $0.kind != .equal }.reduce(0) { $0 + $1.text.count }
        let equal = oldSegments.filter { $0.kind == .equal }.reduce(0) { $0 + $1.text.count }
        let total = oldLength + newLength
        let ratio = total > 0 ? Double(2 * equal) / Double(total) : 1
        return SegmentStats(hunks: hunks, changed: changed, equal: equal, ratio: ratio)
    }

    private static func hunkCount(_ segments: [TextSegment]) -> Int {
        var count = 0
        var inChange = false
        for segment in segments {
            if segment.kind == .equal {
                inChange = false
            } else if !inChange {
                count += 1
                inChange = true
            }
        }
        return count
    }

    // MARK: - 相似度

    private static func similarity(_ a: DiffLine, _ b: DiffLine) -> Double {
        similarity(a, norm(a), b, norm(b))
    }

    /// 已经算过 norm 的版本：align 的 m×n 循环里复用，省掉重复的字符串处理。
    private static func similarity(_ a: DiffLine, _ na: String, _ b: DiffLine, _ nb: String) -> Double {
        guard !na.isEmpty, !nb.isEmpty else { return 0 }
        // 共同字符数不可能超过较短的一行，长度差太大时直接判为不相似，
        // 省掉绝大多数字符级 LCS。
        let shorter = min(na.count, nb.count), longer = max(na.count, nb.count)
        var bonus = 0.0
        if a.kind == b.kind { bonus += 0.06 }
        if (a.kind == .list || a.kind == .table) && b.kind == a.kind { bonus += 0.06 }
        let upperBound = Double(2 * shorter) / Double(shorter + longer) + bonus
        if upperBound < 0.45 { return upperBound }
        let common = lcsLength(Array(na), Array(nb))
        let ratio = Double(2 * common) / Double(na.count + nb.count) + bonus
        return min(1, ratio)
    }

    private static func norm(_ line: DiffLine) -> String {
        let (_, body, trailing) = splitMarkers(line.text, kind: line.kind)
        var text = body + trailing
        // 竖线不能直接删掉：删了 `| 甲 | 乙 |` 和 `| 甲乙 |` 会变成同一个字符串。
        text = text.replacingOccurrences(of: "|", with: "\u{FF5C}")
        return String(text.filter { !$0.isWhitespace })
    }

    private static func lcsLength(_ a: [Character], _ b: [Character]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var previous = Array(repeating: 0, count: b.count + 1)
        var current = previous
        for charA in a {
            for j in 1...b.count {
                if charA == b[j - 1] {
                    current[j] = previous[j - 1] + 1
                } else {
                    current[j] = max(previous[j], current[j - 1])
                }
            }
            swap(&previous, &current)
            for j in 0...b.count { current[j] = 0 }
        }
        return previous[b.count]
    }

    // MARK: - marker / body / trailing

    private static func splitMarkers(_ text: String, kind: PseudoLineKind) -> (String, String, String) {
        var body = text
        var marker = ""
        switch kind {
        case .list:
            if let value = listMarker(body) {
                marker = value
                body.removeFirst(value.count)
            }
        case .heading:
            if let value = headingMarker(body) {
                marker = value
                body.removeFirst(value.count)
            }
        default:
            break
        }
        if let last = body.last, last == "：" || last == ":" {
            body.removeLast()
            return (marker, body, String(last))
        }
        return (marker, body, "")
    }

    private static func listMarker(_ text: String) -> String? {
        for prefix in ["- ", "* ", "+ "] where text.hasPrefix(prefix) { return prefix }
        let chars = Array(text)
        var i = 0
        while i < chars.count && chars[i].isNumber { i += 1 }
        guard i > 0, i < chars.count, chars[i] == "." || chars[i] == ")" else { return nil }
        i += 1
        var marker = String(chars[0..<i])
        while i < chars.count && (chars[i] == " " || chars[i] == "\t") {
            marker.append(chars[i]); i += 1
        }
        return marker
    }

    private static func headingMarker(_ text: String) -> String? {
        let chars = Array(text)
        var i = 0
        while i < chars.count && chars[i] == "#" { i += 1 }
        guard (1...6).contains(i), i < chars.count else { return nil }
        guard chars[i] == " " || chars[i] == "\t" else { return nil }
        while i < chars.count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
        return String(chars[0..<i])
    }
}

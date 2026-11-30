import Foundation

/// 文本中的一个占位符：`【名称】`、`【名称（cN）】` 或 `【名称（c）】`。
struct PlaceholderToken: Equatable {
    /// 整个 `【…】` 的范围。
    let range: NSRange
    /// `（cN）` / `（c）` 后缀的范围；没有颜色后缀时为 nil。
    let suffixRange: NSRange?
    /// 1 起始的颜色序号；`（c）` 或没有后缀时为 nil。
    let colorIndex: Int?
    /// 内容跨行时按代码块渲染。
    let isBlock: Bool
}

enum PlaceholderSyntax {
    static let tokenPattern = try! NSRegularExpression(pattern: "【[^】]+】")
    static let suffixPattern = try! NSRegularExpression(pattern: "(?i)[（(]\\s*c\\s*(\\d{1,2})?\\s*[）)]\\s*$")

    /// 最终成品：去掉 `【】` 和 `（cN）/（c）`，只保留占位符里面的内容。
    /// 预览界面仍然用带括号的文本显示，只有复制时才用这个结果。
    static func plainText(_ text: String) -> String {
        let tokens = tokens(in: text)
        guard !tokens.isEmpty else { return text }
        let ns = text as NSString
        var result = ""
        var cursor = 0
        for token in tokens {
            guard token.range.location >= cursor else { continue }
            result += ns.substring(with: NSRange(location: cursor,
                                                 length: token.range.location - cursor))
            let inner: NSRange
            if let suffix = token.suffixRange {
                inner = NSRange(location: token.range.location + 1,
                                length: max(0, suffix.location - token.range.location - 1))
            } else {
                inner = NSRange(location: token.range.location + 1,
                                length: max(0, token.range.length - 2))
            }
            result += ns.substring(with: inner)
            cursor = NSMaxRange(token.range)
        }
        result += ns.substring(from: cursor)
        return result
    }

    /// 按出现顺序返回所有占位符及其颜色序号。
    static func tokens(in text: String) -> [PlaceholderToken] {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        return tokenPattern.matches(in: text, range: full).compactMap { match in
            let inner = NSRange(location: match.range.location + 1, length: match.range.length - 2)
            guard inner.length > 0 else { return nil }
            let innerText = ns.substring(with: inner) as NSString
            var suffixRange: NSRange?
            var colorIndex: Int?
            if let suffix = suffixPattern.firstMatch(in: innerText as String,
                                                      range: NSRange(location: 0, length: innerText.length)) {
                suffixRange = NSRange(location: inner.location + suffix.range.location, length: suffix.range.length)
                if suffix.numberOfRanges > 1, suffix.range(at: 1).location != NSNotFound {
                    colorIndex = Int(innerText.substring(with: suffix.range(at: 1)))
                }
            }
            let newline = innerText.rangeOfCharacter(from: .newlines)
            return PlaceholderToken(range: match.range, suffixRange: suffixRange, colorIndex: colorIndex,
                                   isBlock: newline.location != NSNotFound)
        }
    }
}

/// 占位符取色规则：`（cN）` 序号优先，其次是用样式记录的旧颜色，最后退回调色板首色。
/// 编辑器、只读预览、工作台预览三处都必须用这一份判断，否则同一段文字在不同地方会变色。
enum PlaceholderColor {
    static func resolve(index: Int?, stored: String?, palette: [String]) -> String {
        if let index, index >= 1, index <= palette.count { return palette[index - 1] }
        if let stored { return stored }
        return palette.first ?? PlaceholderPalette.defaults[0]
    }
}

enum PlaceholderPalette {
    /// 默认七色彩虹。
    static let defaults = ["#E85D5D", "#E8A23A", "#E8D24A", "#66BB88", "#4DB6AC", "#5DADE2", "#9B72CF"]
    static let maximum = 20
}
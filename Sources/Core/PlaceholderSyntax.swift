import Foundation

/// 文本中的一个占位符：`【名称】` 或 `【名称（cN）】`。
struct PlaceholderToken: Equatable {
    /// 整个 `【…】` 的范围。
    let range: NSRange
    /// `（cN）` 后缀的范围；没有颜色序号时为 nil。
    let suffixRange: NSRange?
    /// 1 起始的颜色序号；没有后缀时为 nil。
    let colorIndex: Int?
    /// 内容跨行时按代码块渲染。
    let isBlock: Bool
}

enum PlaceholderSyntax {
    static let tokenPattern = try! NSRegularExpression(pattern: "【[^】]+】")
    static let suffixPattern = try! NSRegularExpression(pattern: "(?i)[（(]\\s*c\\s*(\\d{1,2})\\s*[）)]\\s*$")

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

enum PlaceholderPalette {
    /// 默认七色彩虹。
    static let defaults = ["#E85D5D", "#E8A23A", "#E8D24A", "#66BB88", "#4DB6AC", "#5DADE2", "#9B72CF"]
    static let maximum = 20
}
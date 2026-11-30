import Foundation

struct WorkbenchPreviewSegment: Identifiable, Equatable {
    let id: UUID
    let name: String
    let color: String
    /// 这段正文在预览全文中的范围（UTF-16）。
    let range: NSRange
}

struct WorkbenchPreviewPlaceholder: Identifiable, Equatable {
    let id: String
    /// 原始占位符名称，编辑时按它归并同名占位符。
    let name: String
    let color: String
    /// 预览全文中的范围，包含 `【】`。
    let range: NSRange
    let moduleID: UUID
    /// 全文中第几处，从 1 开始。
    let occurrence: Int
}

struct WorkbenchPreview: Equatable {
    /// 已去掉 `（cN）`、已应用替换内容的纯文本。
    let text: String
    let segments: [WorkbenchPreviewSegment]
    let placeholders: [WorkbenchPreviewPlaceholder]
    /// 可直接存进提示词草稿的占位符样式。
    let styles: [PlaceholderStyle]
}

extension WorkbenchState {
    /// 生成“生成预览”窗口用的成品：模块之间空一行，占位符后缀被去掉，
    /// `edits` 以原始占位符名称为键，只替换 `【】` 里面的内容。
    func preview(palette: [String], edits: [String: String] = [:]) -> WorkbenchPreview {
        var text = ""
        var segments: [WorkbenchPreviewSegment] = []
        var placeholders: [WorkbenchPreviewPlaceholder] = []
        var styles: [PlaceholderStyle] = []
        var occurrence = 0

        for card in cards where !card.body.isEmpty {
            if !text.isEmpty { text += "\n\n" }
            let moduleStart = (text as NSString).length
            let rendered = Self.render(card: card, palette: palette, edits: edits)
            text += rendered.text
            let moduleLength = (rendered.text as NSString).length
            segments.append(WorkbenchPreviewSegment(id: card.id,
                                                    name: card.name,
                                                    color: card.color,
                                                    range: NSRange(location: moduleStart, length: moduleLength)))
            for item in rendered.placeholders {
                occurrence += 1
                let range = NSRange(location: moduleStart + item.range.location, length: item.range.length)
                placeholders.append(WorkbenchPreviewPlaceholder(
                    id: "\(card.id.uuidString)-\(range.location)-\(item.name)",
                    name: item.name,
                    color: item.color,
                    range: range,
                    moduleID: card.id,
                    occurrence: occurrence
                ))
                styles.append(PlaceholderStyle(location: range.location, length: range.length, color: item.color))
            }
        }

        return WorkbenchPreview(text: text,
                                segments: segments,
                                placeholders: placeholders,
                                styles: styles)
    }

    private struct RenderedModule {
        let text: String
        let placeholders: [(name: String, range: NSRange, color: String)]
    }

    private static func render(card: WorkbenchModule, palette: [String],
                               edits: [String: String]) -> RenderedModule {
        let ns = card.body as NSString
        let tokens = PlaceholderSyntax.tokens(in: card.body)
        var text = ""
        var placeholders: [(name: String, range: NSRange, color: String)] = []
        var cursor = 0

        for token in tokens {
            guard token.range.location >= cursor else { continue }
            text += ns.substring(with: NSRange(location: cursor,
                                               length: token.range.location - cursor))

            let inner: NSRange
            if let suffix = token.suffixRange {
                inner = NSRange(location: token.range.location + 1,
                                length: max(0, suffix.location - token.range.location - 1))
            } else {
                inner = NSRange(location: token.range.location + 1,
                                length: max(0, token.range.length - 2))
            }
            let original = ns.substring(with: inner).trimmingCharacters(in: .whitespacesAndNewlines)
            let replacement = edits[original].flatMap { $0.isEmpty ? nil : $0 } ?? original
            let tokenText = "【\(replacement)】"
            let start = (text as NSString).length
            text += tokenText
            let color = resolvedColor(for: token, styles: card.styles, palette: palette)
            placeholders.append((original,
                                 NSRange(location: start, length: (tokenText as NSString).length),
                                 color))
            cursor = NSMaxRange(token.range)
        }

        text += ns.substring(from: cursor)
        return RenderedModule(text: text, placeholders: placeholders)
    }

    private static func resolvedColor(for token: PlaceholderToken,
                                      styles: [PlaceholderStyle],
                                      palette: [String]) -> String {
        let stored = styles.first(where: {
            $0.location <= token.range.location && token.range.location < $0.location + $0.length
        })?.color
        return PlaceholderColor.resolve(index: token.colorIndex, stored: stored, palette: palette)
    }
}
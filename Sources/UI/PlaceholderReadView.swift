import AppKit
import SwiftUI

/// 只读、自动高度的占位符正文。用于工作台卡片展开后的完整预览。
/// 不放进 NSScrollView，高度由内容决定，避免卡片里再套一层滚动。
struct PlaceholderReadView: NSViewRepresentable {
    let identity: EditorIdentity
    var palette: [String] = []
    let text: String
    let styles: [PlaceholderStyle]

    final class Coordinator {
        var lastIdentity: EditorIdentity?
        var lastText = ""
        var lastStyles: [PlaceholderStyle] = []
        var lastPalette: [String] = []
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> TokenTextView {
        let view = TokenTextView()
        view.isEditable = false
        view.isSelectable = false
        view.isRichText = true
        view.drawsBackground = false
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textContainerInset = NSSize(width: 0, height: 2)
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = false
        return view
    }

    func updateNSView(_ view: TokenTextView, context: Context) {
        view.palette = palette
        let coordinator = context.coordinator
        let textChanged = coordinator.lastIdentity != identity || coordinator.lastText != text
        let stylesChanged = coordinator.lastStyles != styles
        let paletteChanged = coordinator.lastPalette != palette
        if textChanged || stylesChanged {
            view.string = text
            view.seedStyles(styles)
            coordinator.lastIdentity = identity
            coordinator.lastText = text
            coordinator.lastStyles = styles
        }
        if textChanged || stylesChanged || paletteChanged {
            coordinator.lastPalette = palette
            view.applyAppearance(force: true)
        }
        view.needsDisplay = true
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: TokenTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 1,
              let container = view.textContainer,
              let layout = view.layoutManager else { return nil }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        let height = ceil(used.height + view.textContainerInset.height * 2)
        return CGSize(width: width, height: max(18, height))
    }
}

/// 卡片收起时的两三行预览：保留占位符颜色，但去掉隐藏的 `（cN）` 后缀。
enum PlaceholderPreviewText {
    static func attributed(_ body: String, styles: [PlaceholderStyle], palette: [String]) -> AttributedString {
        guard !body.isEmpty else { return AttributedString() }
        let tokens = PlaceholderSyntax.tokens(in: body)
        guard !tokens.isEmpty else { return AttributedString(body) }

        let ns = body as NSString
        var clean = ""
        var ranges: [(NSRange, String)] = []
        var cursor = 0
        for token in tokens {
            guard token.range.location >= cursor else { continue }
            clean += ns.substring(with: NSRange(location: cursor, length: token.range.location - cursor))
            let tokenText: String
            if let suffix = token.suffixRange {
                let inner = NSRange(location: token.range.location + 1,
                                    length: max(0, suffix.location - token.range.location - 1))
                tokenText = "【" + ns.substring(with: inner) + "】"
            } else {
                tokenText = ns.substring(with: token.range)
            }
            let start = (clean as NSString).length
            clean += tokenText
            ranges.append((NSRange(location: start, length: (tokenText as NSString).length),
                           resolvedColor(for: token, styles: styles, palette: palette)))
            cursor = NSMaxRange(token.range)
        }
        clean += ns.substring(from: cursor)

        let attributed = NSMutableAttributedString(string: clean)
        for (range, hex) in ranges {
            attributed.addAttribute(.foregroundColor, value: NSColor(hex: hex, fallback: 0x5DADE2), range: range)
        }
        return AttributedString(attributed)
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
import AppKit
import SwiftUI

struct PlaceholderInsertion: Identifiable {
    let id = UUID()
    let label: String
    let index: Int
    let color: String
}

/// 编辑器的稳定身份。工作台模块使用 UUID，提示词使用数据库 ID，避免哈希值碰撞。
enum EditorIdentity: Hashable {
    case prompt(Int)
    case module(UUID)
}

private extension NSAttributedString.Key {
    static let placeholderColor = NSAttributedString.Key("PromptShelfPlaceholderColor")
}

final class TokenTextView: NSTextView {
    var palette: [String] = []
    private var isApplyingAppearance = false
    private var lastAppliedText = ""
    private var lastAppliedPalette: [String] = []
    private var lastHiddenSuffixes: Set<Int> = []

    private var baseFont: NSFont { font ?? .monospacedSystemFont(ofSize: 14, weight: .regular) }

    /// 载入旧版本或旧草稿时，用样式里保存的颜色作为没有 `cN` 的占位符的兜底色。
    func seedStyles(_ styles: [PlaceholderStyle]) {
        guard let storage = textStorage else { return }
        storage.beginEditing()
        for style in styles {
            let range = NSRange(location: style.location, length: style.length)
            guard NSMaxRange(range) <= storage.length else { continue }
            storage.addAttribute(.placeholderColor, value: style.color, range: range)
        }
        storage.endEditing()
    }

    func resolvedColor(for token: PlaceholderToken) -> String {
        if let index = token.colorIndex, index >= 1, index <= palette.count {
            return palette[index - 1]
        }
        if let stored = textStorage?.attribute(.placeholderColor, at: token.range.location, effectiveRange: nil) as? String {
            return stored
        }
        return palette.first ?? PlaceholderPalette.defaults[0]
    }

    /// 应用颜色；隐藏没有聚焦的占位符里的 `（cN）`，让用户只看到 `【名称】`。
    func applyAppearance() {
        guard let storage = textStorage, !isApplyingAppearance, !hasMarkedText() else { return }
        let text = string
        let tokens = PlaceholderSyntax.tokens(in: text)
        let full = NSRange(location: 0, length: (text as NSString).length)
        let selection = selectedRange()

        let colors = tokens.map { resolvedColor(for: $0) }
        var hidden: Set<Int> = []
        for token in tokens {
            guard let suffix = token.suffixRange else { continue }
            if !isEditing(token, selection: selection) { hidden.insert(suffix.location) }
        }

        guard text != lastAppliedText || palette != lastAppliedPalette || hidden != lastHiddenSuffixes else { return }
        isApplyingAppearance = true
        defer { isApplyingAppearance = false }

        let undo = undoManager
        undo?.disableUndoRegistration()
        storage.beginEditing()
        storage.addAttribute(.font, value: baseFont, range: full)
        storage.addAttribute(.foregroundColor, value: NSColor.labelColor, range: full)
        storage.removeAttribute(.placeholderColor, range: full)
        for (index, token) in tokens.enumerated() {
            storage.addAttribute(.placeholderColor, value: colors[index], range: token.range)
            if let suffix = token.suffixRange, hidden.contains(suffix.location) {
                storage.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: 0.1, weight: .regular), range: suffix)
                storage.addAttribute(.foregroundColor, value: NSColor.clear, range: suffix)
            }
        }
        storage.endEditing()
        undo?.enableUndoRegistration()

        lastAppliedText = text
        lastAppliedPalette = palette
        lastHiddenSuffixes = hidden
        needsDisplay = true
    }

    private func isEditing(_ token: PlaceholderToken, selection: NSRange) -> Bool {
        if selection.length > 0 {
            return NSIntersectionRange(selection, token.range).length > 0
        }
        return selection.location > token.range.location && selection.location < NSMaxRange(token.range)
    }

    func currentStyles() -> [PlaceholderStyle] {
        PlaceholderSyntax.tokens(in: string).map { token in
            PlaceholderStyle(location: token.range.location, length: token.range.length,
                             color: resolvedColor(for: token))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if let layoutManager, let textContainer, let storage = textStorage {
            for token in PlaceholderSyntax.tokens(in: string) {
                let glyphs = layoutManager.glyphRange(forCharacterRange: token.range, actualCharacterRange: nil)
                let textRect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
                // 只比文字大一点点，避免盖住相邻字符。
                let rect = NSRect(x: textRect.minX + textContainerOrigin.x - 2,
                                  y: textRect.minY + textContainerOrigin.y - 1,
                                  width: textRect.width + 4,
                                  height: textRect.height + 2)
                guard rect.intersects(dirtyRect) else { continue }
                let hex = (storage.attribute(.placeholderColor, at: token.range.location, effectiveRange: nil) as? String)
                    ?? palette.first ?? PlaceholderPalette.defaults[0]
                let color = Self.color(hex)
                color.withAlphaComponent(0.28).setFill()
                color.withAlphaComponent(0.65).setStroke()
                let pill = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
                pill.lineWidth = 1
                pill.fill()
                pill.stroke()
            }
        }
        super.draw(dirtyRect)
    }

    private static func color(_ hex: String) -> NSColor {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0xE85D5D
        return NSColor(red: CGFloat((value >> 16) & 255) / 255,
                       green: CGFloat((value >> 8) & 255) / 255,
                       blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}

struct PlaceholderEditor: NSViewRepresentable {
    let identity: EditorIdentity
    var editable = true
    var palette: [String] = []
    @Binding var text: String
    @Binding var styles: [PlaceholderStyle]
    @Binding var insertion: PlaceholderInsertion?

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PlaceholderEditor
        var loadedIdentity: EditorIdentity?
        var lastBoundText = ""
        var lastInsertionID: UUID?
        var lastPalette: [String]?

        init(_ parent: PlaceholderEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? TokenTextView else { return }
            parent.text = view.string
            if !view.hasMarkedText() {
                view.applyAppearance()
                parent.styles = view.currentStyles()
            }
            view.needsDisplay = true
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? TokenTextView else { return }
            view.applyAppearance()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let view = TokenTextView()
        view.delegate = context.coordinator
        view.isEditable = editable
        view.isRichText = true
        view.allowsUndo = true
        view.drawsBackground = false
        view.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        view.textColor = .labelColor
        view.textContainerInset = NSSize(width: 8, height: 8)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.palette = palette
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? TokenTextView else { return }
        context.coordinator.parent = self
        view.isEditable = editable
        view.palette = palette

        var needsAppearance = false
        if context.coordinator.loadedIdentity != identity ||
            (context.coordinator.lastBoundText != text && view.string != text) {
            view.string = text
            view.seedStyles(styles)
            context.coordinator.loadedIdentity = identity
            needsAppearance = true
        }
        if context.coordinator.lastPalette != palette {
            context.coordinator.lastPalette = palette
            needsAppearance = true
        }
        context.coordinator.lastBoundText = text
        if needsAppearance { view.applyAppearance() }

        if let insertion, context.coordinator.lastInsertionID != insertion.id {
            context.coordinator.lastInsertionID = insertion.id
            let token = "【\(insertion.label)（c\(insertion.index)）】"
            let selection = view.selectedRange()
            if let storage = view.textStorage, NSMaxRange(selection) <= storage.length {
                storage.replaceCharacters(in: selection, with: token)
                let range = NSRange(location: selection.location, length: (token as NSString).length)
                storage.addAttribute(.placeholderColor, value: insertion.color, range: range)
                view.setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
                view.didChangeText()
                view.applyAppearance()
                let insertedText = view.string
                let insertedStyles = view.currentStyles()
                view.needsDisplay = true
                view.window?.makeFirstResponder(view)
                DispatchQueue.main.async {
                    self.text = insertedText
                    self.styles = insertedStyles
                    self.insertion = nil
                }
            }
        }
    }
}
import AppKit
import SwiftUI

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
    var onFocus: (() -> Void)?
    private var isApplyingAppearance = false
    private var lastAppliedText = ""
    private var lastAppliedPalette: [String] = []
    private var lastHiddenSuffixes: Set<Int> = []

    private lazy var baseFont = font ?? NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)

    override func becomeFirstResponder() -> Bool {
        let focused = super.becomeFirstResponder()
        if focused { onFocus?() }
        return focused
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        onFocus?()
    }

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
        let stored = textStorage?.attribute(.placeholderColor, at: token.range.location,
                                            effectiveRange: nil) as? String
        return PlaceholderColor.resolve(index: token.colorIndex, stored: stored, palette: palette)
    }

    /// 应用颜色；隐藏没有聚焦的占位符里的 `（cN）`，让用户只看到 `【名称】`。
    func applyAppearance(force: Bool = false) {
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

        guard force || text != lastAppliedText || palette != lastAppliedPalette || hidden != lastHiddenSuffixes else { return }
        isApplyingAppearance = true
        defer { isApplyingAppearance = false }

        let undo = undoManager
        undo?.disableUndoRegistration()
        storage.beginEditing()
        storage.addAttribute(.font, value: baseFont, range: full)
        storage.addAttribute(.foregroundColor, value: NSColor.labelColor, range: full)
        storage.removeAttribute(.placeholderColor, range: full)
        let tokenFont = NSFont.monospacedSystemFont(ofSize: baseFont.pointSize, weight: .semibold)
        for (index, token) in tokens.enumerated() {
            storage.addAttributes([
                .placeholderColor: colors[index],
                .foregroundColor: NSColor(hex: colors[index], fallback: 0xE85D5D),
                .font: tokenFont
            ], range: token.range)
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

    /// 从编辑器里用 ⌘C 复制时也去掉占位符标记，只保留内容。
    override func copy(_ sender: Any?) {
        let range = selectedRange()
        let selected = range.length > 0 ? (string as NSString).substring(with: range) : string
        Clipboard.copy(selected)
    }

}

struct PlaceholderEditor: NSViewRepresentable {
    @Environment(\.appAccent) private var accent
    let identity: EditorIdentity
    var editable = true
    var palette: [String] = []
    var onFocus: (() -> Void)? = nil
    var focusOnMount = false
    @Binding var text: String
    @Binding var styles: [PlaceholderStyle]

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PlaceholderEditor
        var loadedIdentity: EditorIdentity?
        var lastBoundText = ""
        var lastPalette: [String]?
        var initialFocusRequested = false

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
        view.onFocus = { [weak coordinator = context.coordinator] in coordinator?.parent.onFocus?() }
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
        applyAccent(to: view)
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? TokenTextView else { return }
        context.coordinator.parent = self
        view.onFocus = { [weak coordinator = context.coordinator] in coordinator?.parent.onFocus?() }
        view.isEditable = editable
        view.palette = palette
        applyAccent(to: view)

        var needsAppearance = false
        var forceAppearance = false
        var savedSelection: NSRange?
        var savedScrollOrigin: NSPoint?
        if context.coordinator.loadedIdentity != identity ||
            (context.coordinator.lastBoundText != text && view.string != text) {
            if context.coordinator.loadedIdentity == identity {
                savedSelection = view.selectedRange()
                savedScrollOrigin = scroll.contentView.bounds.origin
            }
            view.undoManager?.removeAllActions()
            view.string = text
            view.seedStyles(styles)
            context.coordinator.loadedIdentity = identity
            needsAppearance = true
            forceAppearance = true
        }
        if context.coordinator.lastPalette != palette {
            context.coordinator.lastPalette = palette
            needsAppearance = true
        }
        context.coordinator.lastBoundText = text
        if needsAppearance { view.applyAppearance(force: forceAppearance) }
        if let savedSelection {
            let length = (view.string as NSString).length
            let start = min(savedSelection.location, length)
            view.setSelectedRange(NSRange(location: start, length: min(savedSelection.length, length - start)))
        }
        if let savedScrollOrigin {
            scroll.contentView.scroll(to: savedScrollOrigin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        if focusOnMount && !context.coordinator.initialFocusRequested {
            context.coordinator.initialFocusRequested = true
            DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        }
    }

    /// 正文里的光标和选区也跟随全局高亮色。
    private func applyAccent(to view: NSTextView) {
        let tint = NSColor(accent)
        view.insertionPointColor = tint
        view.selectedTextAttributes = [
            .backgroundColor: tint.withAlphaComponent(0.24)
        ]
    }
}

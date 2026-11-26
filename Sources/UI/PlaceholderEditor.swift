import AppKit
import SwiftUI

struct PlaceholderInsertion: Identifiable {
    let id = UUID()
    let label: String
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

private final class TokenTextView: NSTextView {
    static let tokenPattern = try! NSRegularExpression(pattern: "【[^】\\n]+】")

    func applyStyles(_ styles: [PlaceholderStyle]) {
        guard let storage = textStorage else { return }
        let full = NSRange(location: 0, length: storage.length)
        storage.removeAttribute(.placeholderColor, range: full)
        for style in styles {
            let range = NSRange(location: style.location, length: style.length)
            if NSMaxRange(range) <= storage.length {
                storage.addAttribute(.placeholderColor, value: style.color, range: range)
            }
        }
        needsDisplay = true
    }

    func currentStyles() -> [PlaceholderStyle] {
        guard let storage = textStorage else { return [] }
        let range = NSRange(location: 0, length: (string as NSString).length)
        return Self.tokenPattern.matches(in: string, range: range).map { match in
            let color = storage.attribute(.placeholderColor, at: match.range.location, effectiveRange: nil) as? String
            return PlaceholderStyle(location: match.range.location, length: match.range.length,
                                    color: color ?? "#E8A23A")
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if let layoutManager, let textContainer, let storage = textStorage {
            let range = NSRange(location: 0, length: (string as NSString).length)
            for match in Self.tokenPattern.matches(in: string, range: range) {
                let glyphs = layoutManager.glyphRange(forCharacterRange: match.range, actualCharacterRange: nil)
                let textRect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
                let rect = NSRect(x: textRect.minX + textContainerOrigin.x - 4,
                                  y: textRect.minY + textContainerOrigin.y - 2,
                                  width: textRect.width + 8, height: textRect.height + 4)
                guard rect.intersects(dirtyRect) else { continue }
                let hex = storage.attribute(.placeholderColor, at: match.range.location, effectiveRange: nil) as? String ?? "#E8A23A"
                let color = Self.color(hex)
                color.withAlphaComponent(0.28).setFill()
                color.withAlphaComponent(0.75).setStroke()
                let pill = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
                pill.lineWidth = 1
                pill.fill()
                pill.stroke()
            }
        }
        super.draw(dirtyRect)
    }

    private static func color(_ hex: String) -> NSColor {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0xE8A23A
        return NSColor(red: CGFloat((value >> 16) & 255) / 255,
                       green: CGFloat((value >> 8) & 255) / 255,
                       blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}

struct PlaceholderEditor: NSViewRepresentable {
    let identity: EditorIdentity
    var editable = true
    @Binding var text: String
    @Binding var styles: [PlaceholderStyle]
    @Binding var insertion: PlaceholderInsertion?

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PlaceholderEditor
        var loadedIdentity: EditorIdentity?
        var lastBoundText = ""
        var lastInsertionID: UUID?

        init(_ parent: PlaceholderEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? TokenTextView else { return }
            parent.text = view.string
            parent.styles = view.currentStyles()
            view.needsDisplay = true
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
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? TokenTextView else { return }
        context.coordinator.parent = self
        view.isEditable = editable
        if context.coordinator.loadedIdentity != identity ||
            (context.coordinator.lastBoundText != text && view.string != text) {
            view.string = text
            view.applyStyles(styles)
            context.coordinator.loadedIdentity = identity
        }
        context.coordinator.lastBoundText = text
        if let insertion, context.coordinator.lastInsertionID != insertion.id {
            context.coordinator.lastInsertionID = insertion.id
            let token = "【\(insertion.label)】"
            let selection = view.selectedRange()
            if let storage = view.textStorage, NSMaxRange(selection) <= storage.length {
                storage.replaceCharacters(in: selection, with: token)
                let range = NSRange(location: selection.location, length: (token as NSString).length)
                storage.addAttribute(.placeholderColor, value: insertion.color, range: range)
                view.setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
                view.didChangeText()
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
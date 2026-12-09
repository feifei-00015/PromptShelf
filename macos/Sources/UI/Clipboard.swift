import AppKit

/// 统一的剪贴板写入：显示时保留占位符，复制时去掉 `【】` 和 `（cN）/（c）`，只保留内容；
/// 然后提供 UTF-8 / 旧类型 / UTF-16 三种表示。
enum Clipboard {
    static func copy(_ text: String) {
        let clean = PlaceholderSyntax.plainText(text)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        let item = NSPasteboardItem()
        item.setString(clean, forType: .string)
        // 有些编辑器/中文应用优先取带 BOM 的 UTF-16；只给 UTF-8 时它们可能按
        // 本地编码转换，显示成乱码。
        if let utf16 = clean.data(using: .utf16) {
            item.setData(utf16, forType: NSPasteboard.PasteboardType("public.utf16-external-plain-text"))
        }
        if !pasteboard.writeObjects([item]) {
            pasteboard.clearContents()
            pasteboard.setString(clean, forType: .string)
        }
    }
}

import AppKit
import SwiftUI

func color(hex: String) -> Color {
    let value = Int(hex.dropFirst(), radix: 16) ?? 0xE8A23A
    return Color(red: Double((value >> 16) & 255) / 255,
                 green: Double((value >> 8) & 255) / 255,
                 blue: Double(value & 255) / 255)
}

func colorHex(_ color: Color) -> String {
    let value = NSColor(color).usingColorSpace(.deviceRGB) ?? .orange
    return String(format: "#%02X%02X%02X", Int(value.redComponent * 255),
                  Int(value.greenComponent * 255), Int(value.blueComponent * 255))
}

func workbenchColor(_ hex: String) -> Color {
    let n = Int(hex.dropFirst(), radix: 16) ?? 0x5DADE2
    return Color(red: Double((n >> 16) & 255) / 255, green: Double((n >> 8) & 255) / 255, blue: Double(n & 255) / 255)
}

extension Color {
    var hexString: String { colorHex(self) }
}

struct PaneHeader<Accessory: View>: View {
    let title: String
    let systemImage: String
    let accessory: Accessory

    init(_ title: String, systemImage: String, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.systemImage = systemImage
        self.accessory = accessory()
    }

    var body: some View {
        HStack {
            Label(title, systemImage: systemImage).font(.headline)
            Spacer()
            accessory
        }
        .padding(.horizontal, 12).frame(height: 54)
    }
}

struct SidebarControls: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        HStack(spacing: 12) {
            Button { model.libraryVisible.toggle() } label: { Image(systemName: "sidebar.left") }
                .help(model.libraryVisible ? "隐藏文件夹侧栏" : "显示文件夹侧栏")
                .accessibilityLabel(model.libraryVisible ? "隐藏文件夹侧栏" : "显示文件夹侧栏")
                .keyboardShortcut("b", modifiers: .command)
            Button { model.historyVisible.toggle() } label: { Image(systemName: "sidebar.right") }
                .help(model.historyVisible ? "隐藏版本树" : "显示版本树")
                .accessibilityLabel(model.historyVisible ? "隐藏版本树" : "显示版本树")
                .keyboardShortcut("b", modifiers: [.command, .shift])
        }
        .buttonStyle(.plain)
    }
}

struct ModePicker: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        Picker("右侧区域", selection: Binding(get: { model.workbenchMode }, set: { model.setWorkbenchMode($0) })) {
            Text("版本树").tag(false)
            Text("工作台").tag(true)
        }
        .pickerStyle(.segmented).labelsHidden().frame(width: 150)
    }
}

struct PlaceholderComposer: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("插入占位符").font(.headline)
            TextField("名称，例如：网页网址", text: $model.placeholderLabel)
            HStack(spacing: 9) {
                ForEach(model.favoriteColors, id: \.self) { hex in
                    Button { model.placeholderColor = color(hex: hex) } label: {
                        Circle().fill(color(hex: hex)).frame(width: 22, height: 22)
                            .overlay(Circle().stroke(.primary, lineWidth: model.placeholderColor.hexString == hex ? 2 : 0))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("选择颜色 \(hex)")
                }
                ColorPicker("色盘", selection: $model.placeholderColor, supportsOpacity: false)
                    .labelsHidden()
                    .onChange(of: model.placeholderColor) { _, value in model.rememberColor(value) }
            }
            HStack {
                Text("预览：").foregroundStyle(.secondary)
                Text("【\(model.placeholderLabel.isEmpty ? "网页网址" : model.placeholderLabel)】")
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(model.placeholderColor.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
                Spacer()
            }.font(.caption)
            HStack {
                Spacer()
                Button("取消") { model.showPlaceholderPopover = false }
                Button("插入") { model.insertPlaceholder() }
                    .disabled(model.placeholderLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16).frame(width: 310)
    }
}
/// 可拖拽的分栏边界。direction 为 +1 表示向右拖动变宽，-1 表示向左拖动变宽。
struct ResizeHandle: View {
    @Binding var width: CGFloat
    let range: ClosedRange<CGFloat>
    let direction: CGFloat
    @State private var startWidth: CGFloat?
    @State private var hovering = false
    @State private var cursorPushed = false

    var body: some View {
        Rectangle()
            .fill(hovering ? Color.accentColor.opacity(0.45) : Color.gray.opacity(0.22))
            .frame(width: 5)
            .contentShape(Rectangle())
            .onHover { inside in
                hovering = inside
                if inside && !cursorPushed {
                    NSCursor.resizeLeftRight.push()
                    cursorPushed = true
                } else if !inside && cursorPushed {
                    NSCursor.pop()
                    cursorPushed = false
                }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if startWidth == nil { startWidth = width }
                    let base = startWidth ?? width
                    width = min(range.upperBound, max(range.lowerBound, base + direction * value.translation.width))
                }
                .onEnded { _ in startWidth = nil })
            .accessibilityLabel("调整区域宽度")
    }
}

/// 标签颜色的确定性映射：同一个标签名始终得到同一种颜色，不需要额外存储。
enum TagStyle {
    static let palette = ["#5DADE2", "#66BB88", "#BF85D5", "#E8A23A", "#E87686", "#4DB6AC", "#9575CD", "#FFB74D"]

    static func color(for tag: String) -> Color {
        let value = Int(hex(for: tag).dropFirst(), radix: 16) ?? 0
        return Color(red: Double((value >> 16) & 255) / 255,
                     green: Double((value >> 8) & 255) / 255,
                     blue: Double(value & 255) / 255)
    }

    static func hex(for tag: String) -> String {
        var hash: UInt64 = 1469598103934665603
        for scalar in tag.unicodeScalars {
            hash = (hash ^ UInt64(scalar.value)) &* 1099511628211
        }
        return palette[Int(hash % UInt64(palette.count))]
    }
}

/// 垂直方向的分栏边界：向上拖动增加高度。
struct VerticalResizeHandle: View {
    @Binding var height: CGFloat
    let range: ClosedRange<CGFloat>
    @State private var startHeight: CGFloat?
    @State private var hovering = false
    @State private var cursorPushed = false

    var body: some View {
        Rectangle()
            .fill(hovering ? Color.accentColor.opacity(0.45) : Color.gray.opacity(0.22))
            .frame(height: 5)
            .contentShape(Rectangle())
            .onHover { inside in
                hovering = inside
                if inside && !cursorPushed {
                    NSCursor.resizeUpDown.push()
                    cursorPushed = true
                } else if !inside && cursorPushed {
                    NSCursor.pop()
                    cursorPushed = false
                }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if startHeight == nil { startHeight = height }
                    let base = startHeight ?? height
                    height = min(range.upperBound, max(range.lowerBound, base - value.translation.height))
                }
                .onEnded { _ in startHeight = nil })
            .accessibilityLabel("调整标签面板高度")
    }
}

/// 标签胶囊的自动换行布局。
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return CGSize(width: width == .infinity ? x : width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// 资源管理器顶部统一尺寸的图标按钮。
struct ExplorerIconButtonStyle: ButtonStyle {
    var active = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body)
            .foregroundStyle(active ? Color.accentColor : Color.primary)
            .background(active ? Color.accentColor.opacity(0.18)
                        : configuration.isPressed ? Color.primary.opacity(0.14)
                        : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 5))
    }
}

/// 左栏底部区域的尺寸约束，保证垃圾桶展开时仍给树留出空间。
enum ExplorerLayout {
    static let topChromeHeight: CGFloat = 96
    static let trashRowHeight: CGFloat = 28
    static let tagHandleHeight: CGFloat = 5
    static let minTreeHeight: CGFloat = 150
    static let maxTrashListHeight: CGFloat = 180
    static let minTrashListHeight: CGFloat = 60

    static func tagPanelHeight(stored: CGFloat, paneHeight: CGFloat) -> CGFloat {
        let maximum = max(90, paneHeight - topChromeHeight - minTreeHeight - trashRowHeight - minTrashListHeight)
        return min(max(90, stored), maximum)
    }

    static func trashListHeight(itemCount: Int, paneHeight: CGFloat, tagHeight: CGFloat) -> CGFloat {
        let desired = CGFloat(max(itemCount, 1)) * 25 + 12
        let maximum = max(minTrashListHeight,
                          paneHeight - topChromeHeight - minTreeHeight - trashRowHeight
                          - tagHeight - (tagHeight > 0 ? tagHandleHeight : 0))
        return max(44, min(desired, min(maxTrashListHeight, maximum)))
    }

    /// 底部区域占满时，提示词树实际还能拿到的高度。
    static func treeHeight(paneHeight: CGFloat, tagHeight: CGFloat, trashHeight: CGFloat) -> CGFloat {
        max(0, paneHeight - topChromeHeight - tagHeight - trashHeight - trashRowHeight
            - (tagHeight > 0 ? tagHandleHeight : 0) - 3)
    }
}

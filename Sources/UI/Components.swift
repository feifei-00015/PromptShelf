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

struct PlaceholderSettingsView: View {
    @ObservedObject var model: LibraryViewModel

    private let columns = Array(repeating: GridItem(.fixed(22), spacing: 5), count: 10)

    private var displayLabel: String {
        model.placeholderLabel.isEmpty ? "网页网址" : model.placeholderLabel
    }

    private var activeColor: Color {
        color(hex: model.paletteHex(at: model.placeholderActiveIndex))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("占位符设置").font(.headline)
            HStack(spacing: 8) {
                TextField("名称，例如：网页网址", text: $model.placeholderLabel)
                    .textFieldStyle(.roundedBorder)
                Button("插入") { model.insertPlaceholder() }
                    .disabled(model.placeholderLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text("颜色由 c 后面的序号决定，全局生效。点色块修改该序号的颜色。")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            LazyVGrid(columns: columns, spacing: 5) {
                ForEach(Array(model.placeholderPalette.enumerated()), id: \.offset) { index, hex in
                    swatch(index: index, hex: hex)
                }
                if model.placeholderPalette.count < PlaceholderPalette.maximum {
                    Button { model.addPlaceholderColor() } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 22, height: 22)
                            .overlay(Circle().stroke(Color.primary.opacity(0.25),
                                                     style: StrokeStyle(lineWidth: 1, dash: [2, 2])))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("添加一种颜色")
                }
            }
            .frame(width: 10 * 22 + 9 * 5, alignment: .leading)

            if let editing = model.placeholderEditingIndex,
               editing >= 1, editing <= model.placeholderPalette.count {
                HStack(spacing: 8) {
                    Text("颜色 c\(editing)").font(.caption)
                    ColorPicker("", selection: colorBinding(for: editing), supportsOpacity: false)
                        .labelsHidden()
                    Spacer()
                }
            }

            HStack(spacing: 6) {
                Text("预览：").foregroundStyle(.secondary)
                Text("【\(displayLabel)】")
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(activeColor.opacity(0.3), in: RoundedRectangle(cornerRadius: 4))
                Spacer()
                Text("【\(displayLabel)（c\(model.placeholderActiveIndex)）】")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
            }
            .font(.caption)

            HStack {
                Spacer()
                Button("关闭") { model.showPlaceholderPopover = false }
            }
        }
        .padding(16)
        .frame(width: 320)
    }

    private func swatch(index: Int, hex: String) -> some View {
        let number = index + 1
        let selected = model.placeholderActiveIndex == number
        return Button { model.selectPlaceholderColor(index: number) } label: {
            ZStack {
                Circle().fill(color(hex: hex))
                Text("\(number)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(contrastColor(for: hex))
            }
            .frame(width: 22, height: 22)
            .overlay(Circle().stroke(Color.primary.opacity(selected ? 0.85 : 0.15),
                                     lineWidth: selected ? 2 : 1))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("c\(number)")
    }

    private func colorBinding(for index: Int) -> Binding<Color> {
        Binding(get: { color(hex: model.paletteHex(at: index)) },
                set: { model.setPlaceholderColor(index: index - 1, hex: colorHex($0)) })
    }

    private func contrastColor(for hex: String) -> Color {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0
        let r = Double((value >> 16) & 255) / 255
        let g = Double((value >> 8) & 255) / 255
        let b = Double(value & 255) / 255
        return (0.299 * r + 0.587 * g + 0.114 * b) > 0.62 ? .black : .white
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


/// 标签胶囊：矩形主体 + 右侧尖角。
struct TagBadgeShape: Shape {
    var pointLength: CGFloat = 7
    var cornerRadius: CGFloat = 4

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let bodyRight = rect.maxX - pointLength
        path.move(to: CGPoint(x: rect.minX + cornerRadius, y: rect.minY))
        path.addLine(to: CGPoint(x: bodyRight, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: bodyRight, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + cornerRadius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - cornerRadius),
                          control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + cornerRadius))
        path.addQuadCurve(to: CGPoint(x: rect.minX + cornerRadius, y: rect.minY),
                          control: CGPoint(x: rect.minX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

/// 可移除的标签胶囊，颜色由标签名自动分配。
struct EditableTagBadge: View {
    let tag: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(tag).font(.caption)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .frame(width: 13, height: 13)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("移除标签")
        }
        .foregroundStyle(.white)
        .padding(.leading, 8)
        .padding(.trailing, 14)
        .padding(.vertical, 4)
        .background(TagStyle.color(for: tag), in: TagBadgeShape())
    }
}

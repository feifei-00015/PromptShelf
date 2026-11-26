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

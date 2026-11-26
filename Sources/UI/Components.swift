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

struct FolderRow: View {
    let folder: Folder
    let folders: [Folder]
    @Binding var selectedID: Int?

    private var children: [Folder] { folders.filter { $0.parentID == folder.id } }

    var body: some View {
        if children.isEmpty {
            row
        } else {
            DisclosureGroup {
                ForEach(children) { child in
                    FolderRow(folder: child, folders: folders, selectedID: $selectedID)
                }
            } label: { row }
        }
    }

    private var row: some View {
        Button { selectedID = folder.id } label: {
            Label(folder.name, systemImage: "folder.fill")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(FolderButtonStyle(selected: selectedID == folder.id))
    }
}

struct FolderButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(selected ? Color.white : Color.primary)
            .padding(.horizontal, 9).padding(.vertical, 7)
            .background(selected ? Color.accentColor : configuration.isPressed ? Color.gray.opacity(0.15) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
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
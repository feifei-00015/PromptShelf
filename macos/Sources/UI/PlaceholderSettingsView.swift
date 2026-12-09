import SwiftUI

struct PlaceholderSettingsView: View {
    @ObservedObject var model: LibraryViewModel
    @Environment(\.dismiss) private var dismiss

    private let columns = Array(repeating: GridItem(.fixed(28), spacing: 7), count: 10)

    private var activeColor: Color {
        color(hex: model.paletteHex(at: model.placeholderActiveIndex))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("占位符设置").font(.title3.weight(.semibold))
            Text("在正文中输入【名称】或【名称（cN）】即可创建占位符，颜色由 c 后面的序号决定，全局生效。点色块修改该序号的颜色。")
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            LazyVGrid(columns: columns, spacing: 7) {
                ForEach(Array(model.placeholderPalette.enumerated()), id: \.offset) { index, hex in
                    swatch(index: index, hex: hex)
                }
                if model.placeholderPalette.count < PlaceholderPalette.maximum {
                    Button { model.addPlaceholderColor() } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 28, height: 28)
                            .overlay(Circle().stroke(Color.primary.opacity(0.25),
                                                     style: StrokeStyle(lineWidth: 1, dash: [2, 2])))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("添加一种颜色")
                }
            }
            .frame(width: 10 * 28 + 9 * 7, alignment: .leading)

            if let editing = model.placeholderEditingIndex,
               editing >= 1, editing <= model.placeholderPalette.count {
                HStack(spacing: 8) {
                    Text("颜色 c\(editing)").font(.subheadline)
                    ColorPicker("", selection: colorBinding(for: editing), supportsOpacity: false)
                        .labelsHidden()
                    Spacer()
                }
            }

            HStack(spacing: 6) {
                Text("预览：").foregroundStyle(.secondary)
                Text("【占位符预览】")
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(activeColor.opacity(0.3), in: RoundedRectangle(cornerRadius: 4))
                Spacer()
                Text("【占位符预览（c\(model.placeholderActiveIndex)）】")
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
            }
            .font(.subheadline)

            HStack {
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func swatch(index: Int, hex: String) -> some View {
        let number = index + 1
        let selected = model.placeholderActiveIndex == number
        return Button { model.selectPlaceholderColor(index: number) } label: {
            ZStack {
                Circle().fill(color(hex: hex))
                Text("\(number)")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(contrastColor(for: hex))
            }
            .frame(width: 28, height: 28)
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
}

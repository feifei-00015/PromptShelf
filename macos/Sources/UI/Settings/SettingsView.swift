import AppKit
import SwiftUI

/// 全局设置页。语言、明暗外观和高亮色都即时生效。
struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    /// 导出和迁移都基于当前已经打开的数据；启动失败时为 nil。
    let store: LibraryStore?

    @State private var storageMessage: String?
    @State private var storageNeedsRestart = false
    @State private var exportMessage: String?
    @State private var exporting = false

    init(settings: AppSettings, store: LibraryStore? = nil) {
        self.settings = settings
        self.store = store
    }

    private let presets = [
        "#E8A23A", // 默认橙
        "#E05B4B", // 珊瑚红
        "#D65C9A", // 玫红
        "#9B6BD6", // 紫
        "#5D7BE2", // 蓝
        "#3E9F8F", // 青绿
        "#5FAF5A", // 绿
        "#A9784F", // 棕
    ]

    var body: some View {
        Form {
            storageSection
            exportSection

            Section {
                Picker("语言", selection: $settings.language) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.nativeName).tag(language)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                Text("切换后立即生效；提示词正文和标题不会被翻译。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("语言")
            }

            Section {
                Picker("主题", selection: Binding(get: { settings.theme },
                                                  set: { settings.setTheme($0) })) {
                    ForEach(AppTheme.allCases) { theme in
                        Label {
                            Text(LocalizedStringKey(theme.title))
                        } icon: {
                            Image(systemName: theme.systemImage)
                        }
                        .tag(theme)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text("「跟随系统」会随 macOS 的浅色／深色模式自动切换。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("主题")
            }

            Section {
                HStack(spacing: 10) {
                    ForEach(presets, id: \.self) { hex in
                        presetButton(hex)
                    }
                    Spacer(minLength: 0)
                    Text("自定义颜色")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ColorPicker("自定义颜色", selection: colorBinding, supportsOpacity: false)
                        .labelsHidden()
                        .help("打开系统取色器，自定义高亮色")
                }

                HStack(spacing: 8) {
                    Circle()
                        .fill(settings.accentColor)
                        .frame(width: 12, height: 12)
                    Text(settings.accentHex.uppercased())
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("恢复默认橙色") {
                        settings.resetAccent()
                    }
                    .disabled(settings.accentHex.uppercased() == AppSettings.defaultAccentHex)
                }

                accentPreview
                    .padding(.vertical, 2)

                Text("用于选中项、强调按钮、标签页和拖动指示；占位符颜色仍在「占位符设置」里单独调整。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("高亮色")
            }
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 660)
        .environment(\.locale, settings.locale)
        .environment(\.appAccent, settings.accentColor)
        .environment(\.appAccentContrast, settings.accentContrast)
        .tint(settings.accentColor)
    }

    // MARK: - 数据存储

    private var storageSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "internaldrive")
                        .foregroundStyle(.secondary)
                    Text((settings.currentStorageDirectory.path as NSString).abbreviatingWithTildeInPath)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(settings.currentStorageDirectory.path)
                    Spacer(minLength: 8)
                    Button("在 Finder 中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([settings.currentStorageDirectory])
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }

                HStack(spacing: 8) {
                    Button("选择文件夹…") { chooseStorageFolder() }
                        .disabled(store == nil)
                    if store == nil {
                        // 库打不开时最可能的原因就是自定义位置失效，这里必须留一条退路，
                        // 否则用户只能去改 UserDefaults。
                        Button("恢复默认存储位置") {
                            settings.storageFolderPath = nil
                            storageMessage = AppLocalization.string("已恢复默认存储位置，退出并重新打开应用后生效。")
                            storageNeedsRestart = true
                        }
                    }
                    Spacer(minLength: 0)
                }

                if store == nil {
                    Text("当前存储位置打不开。可以恢复默认位置，或把原来的 prompts.sqlite 放回上面的文件夹。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("提示词数据库保存在这里。更换后会把当前数据复制到新文件夹，退出并重新打开应用后生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let storageMessage {
                    Label(storageMessage,
                          systemImage: storageNeedsRestart ? "arrow.clockwise.circle" : "info.circle")
                        .font(.caption)
                        .foregroundStyle(storageNeedsRestart ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text("数据存储")
        }
    }

    private func chooseStorageFolder() {
        guard let store else { return }
        let panel = NSOpenPanel()
        panel.title = AppLocalization.string("选择数据文件夹")
        panel.message = AppLocalization.string("提示词数据库会保存在这个文件夹中。")
        panel.prompt = AppLocalization.string("选择")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appendingPathComponent("prompts.sqlite")
            if target.standardizedFileURL == store.database.url.standardizedFileURL {
                settings.storageFolderPath = folder.path
                settings.pendingStorageSourcePath = nil
                storageNeedsRestart = false
                storageMessage = AppLocalization.string("当前已经在使用这个文件夹。")
                return
            }

            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory)
            if exists && isDirectory.boolValue {
                throw StoreError.invalidInput(AppLocalization.string("目标路径是一个文件夹，不是数据库文件。"))
            }
            if exists {
                if settings.storageFolderPath == folder.path,
                   settings.pendingStorageSourcePath != nil {
                    storageMessage = AppLocalization.string("已选择这个文件夹，退出并重新打开应用后生效。")
                    storageNeedsRestart = true
                    return
                }
                settings.pendingStorageSourcePath = nil
                storageMessage = AppLocalization.string("该文件夹已有 prompts.sqlite，将直接使用它，当前数据不会合并到其中。退出并重新打开应用后生效。")
            } else {
                try store.snapshotDatabase(to: target)
                settings.pendingStorageSourcePath = store.database.url.path
                storageMessage = AppLocalization.string("已把当前数据复制到新文件夹。退出并重新打开应用后生效。")
            }
            settings.storageFolderPath = folder.path
            storageNeedsRestart = true
        } catch {
            storageNeedsRestart = false
            storageMessage = AppLocalization.format("切换失败：%@", error.localizedDescription)
        }
    }

    // MARK: - 下载提示词文件

    private var exportSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "square.and.arrow.down")
                        .foregroundStyle(.secondary)
                    let folder = settings.exportDirectory
                    Text((folder.path as NSString).abbreviatingWithTildeInPath)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(folder.path)
                    Spacer(minLength: 8)
                    Button("在 Finder 中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }

                HStack(spacing: 8) {
                    Button(exporting ? "正在导出…" : "下载全部提示词") { downloadAll() }
                        .disabled(store == nil || exporting)
                    Spacer(minLength: 0)
                }

                if let exportMessage {
                    Text(exportMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("导出到「下载/PromptShelf」，按软件中的文件夹层级存放。每个提示词是 Markdown（含 YAML 元数据）；不包含垃圾桶和版本历史，同名文件会覆盖。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("下载提示词文件")
        }
    }

    private func downloadAll() {
        guard let store else {
            exportMessage = AppLocalization.string("当前没有可导出的数据。")
            return
        }
        let folder = settings.exportDirectory
        PromptFlushCenter.flush()
        let folders = store.folders
        let prompts = store.prompts
        exporting = true
        exportMessage = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Result {
                try PromptExporter.export(folders: folders, prompts: prompts, to: folder)
            }
            DispatchQueue.main.async {
                exporting = false
                switch outcome {
                case .success(let result):
                    exportMessage = AppLocalization.format("已下载 %lld 条提示词到 %@",
                                                           result.promptCount, folder.path)
                    // 导出后直接把 Finder 带到目标文件夹，避免文件藏在 Library 里找不到。
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                case .failure(let error):
                    exportMessage = AppLocalization.format("下载失败：%@", error.localizedDescription)
                }
            }
        }
    }

    private var colorBinding: Binding<Color> {
        Binding(
            get: { settings.accentColor },
            set: { settings.accentHex = colorHex($0) }
        )
    }

    private func presetButton(_ hex: String) -> some View {
        let selected = settings.accentHex.uppercased() == hex.uppercased()
        return Button {
            settings.accentHex = hex
        } label: {
            ZStack {
                Circle()
                    .fill(color(hex: hex))
                    .frame(width: 24, height: 24)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(contrastColor(for: hex))
                }
            }
            .overlay {
                Circle()
                    .strokeBorder(Color.primary.opacity(selected ? 0.55 : 0.12),
                                  lineWidth: selected ? 2 : 1)
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(hex.uppercased())
        .accessibilityLabel(hex.uppercased())
    }

    private var accentPreview: some View {
        HStack(spacing: 10) {
            Label("选中", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(settings.accentContrast)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(settings.accentColor, in: RoundedRectangle(cornerRadius: 5))
            Button("强调按钮") { }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            Button("普通按钮") { }
                .buttonStyle(.bordered)
                .controlSize(.small)
            Spacer(minLength: 0)
        }
    }
}
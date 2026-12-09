import AppKit
import Combine
import SwiftUI

/// “生成预览”独立窗口。窗口不会遮挡工作台，占位符替换和颜色开关都在这里完成。
final class WorkbenchPreviewWindowManager: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private weak var model: LibraryViewModel?
    private var languageObserver: AnyCancellable?

    override init() {
        super.init()
        languageObserver = NotificationCenter.default.publisher(for: .appLanguageDidChange)
            .sink { [weak self] _ in
                self?.window?.title = "PromptShelf · " + AppLocalization.string("生成预览")
            }
    }

    func open(model: LibraryViewModel) {
        self.model = model
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let view = WorkbenchPreviewView(model: model) { [weak self] in
            self?.close()
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 700),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered,
                              defer: false)
        window.title = "PromptShelf · " + AppLocalization.string("生成预览")
        window.contentView = NSHostingView(rootView: AppEnvironment { view })
        window.contentMinSize = NSSize(width: 720, height: 480)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        model?.workbenchPreviewOpen = false
    }
}

private struct WorkbenchPreviewView: View {
    @ObservedObject var model: LibraryViewModel
    let onClose: () -> Void

    @State private var showColors = true
    @State private var showPlaceholders = false
    @State private var edits: [String: String] = [:]
    @State private var copied = false
    @State private var copyTask: Task<Void, Never>?
    @State private var showSave = false
    @State private var pendingSaveBody = ""
    @State private var pendingSaveStyles: [PlaceholderStyle] = []

    private var preview: WorkbenchPreview {
        model.workbench.preview(palette: model.placeholderPalette, edits: edits)
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if preview.text.isEmpty {
                ContentUnavailableView("工作台没有内容", systemImage: "eye.slash",
                                       description: Text("回到工作台添加或填入模块后再生成预览。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    previewPane
                    if showPlaceholders {
                        Divider()
                        placeholderPanel
                            .frame(width: 310)
                    }
                }
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showSave) { saveSheet }
        .onDisappear { copyTask?.cancel() }
    }

    // MARK: - 工具栏

    private var toolbar: some View {
        HStack(spacing: 8) {
            Text("拼接结果")
                .font(.headline)
            Text("\(preview.segments.count) 个模块 · \(preview.placeholders.count) 处占位符")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 8)

            Button { showColors.toggle() } label: {
                Label(LocalizedStringKey(showColors ? "背景色" : "纯文本"),
                      systemImage: showColors ? "eye" : "eye.slash")
            }
            .buttonStyle(EditorActionButtonStyle(active: showColors))
            .help(Text(LocalizedStringKey(showColors ? "只显示纯文本" : "显示模块背景色和占位符颜色")))

            Button { showPlaceholders.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "text.badge.checkmark")
                    Text("占位符替换")
                    if !preview.placeholders.isEmpty {
                        Text("\(preview.placeholders.count)")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.12), in: Capsule())
                    }
                }
            }
            .buttonStyle(EditorActionButtonStyle(active: showPlaceholders))
            .disabled(preview.placeholders.isEmpty)
            .help(Text(LocalizedStringKey(preview.placeholders.isEmpty ? "拼接结果里没有占位符" : "在右侧替换占位符内容")))

            Button { copyPreview() } label: {
                Label(LocalizedStringKey(copied ? "已复制" : "复制"),
                      systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(EditorActionButtonStyle())
            .disabled(preview.text.isEmpty)
            .help("复制纯文本：去掉占位符的【】和（cN）")

            Button { prepareSave() } label: {
                Label("保存为提示词", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(EditorActionButtonStyle())
            .disabled(preview.text.isEmpty)
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
    }

    // MARK: - 预览

    private var previewPane: some View {
        ScrollView {
            if showColors {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(preview.segments) { segment in
                        Text(segmentText(segment))
                            .font(.system(size: 13, design: .monospaced))
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                            .background(color(hex: segment.color).opacity(0.10))
                    }
                }
                .padding(22)
            } else {
                Text(verbatim: preview.text)
                    .font(.system(size: 13, design: .monospaced))
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(22)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    /// 每段正文是一个通栏的浅色背景块，没有卡片边框；占位符再叠一层更明显的颜色。
    private func segmentText(_ segment: WorkbenchPreviewSegment) -> AttributedString {
        let ns = preview.text as NSString
        guard segment.range.location >= 0, NSMaxRange(segment.range) <= ns.length else {
            return AttributedString()
        }
        let source = ns.substring(with: segment.range)
        var attributed = AttributedString(source)
        for placeholder in preview.placeholders where placeholder.moduleID == segment.id {
            let local = NSRange(location: placeholder.range.location - segment.range.location,
                                length: placeholder.range.length)
            guard let range = attributedRange(local, in: source, attributed: attributed) else { continue }
            let color = color(hex: placeholder.color)
            attributed[range].backgroundColor = color.opacity(0.24)
            attributed[range].foregroundColor = color
        }
        return attributed
    }

    private func attributedRange(_ nsRange: NSRange, in source: String,
                                 attributed: AttributedString) -> Range<AttributedString.Index>? {
        guard let stringRange = Range(nsRange, in: source),
              let lower = AttributedString.Index(stringRange.lowerBound, within: attributed),
              let upper = AttributedString.Index(stringRange.upperBound, within: attributed),
              lower <= upper else { return nil }
        return lower..<upper
    }

    // MARK: - 占位符

    private struct PlaceholderGroup: Identifiable {
        let name: String
        let displayName: String
        let color: String
        let occurrences: [WorkbenchPreviewPlaceholder]

        var id: String { name }
        var positions: String {
            occurrences.map { "第 \($0.occurrence) 处" }.joined(separator: "、")
        }
    }

    private var placeholderGroups: [PlaceholderGroup] {
        var order: [String] = []
        var map: [String: [WorkbenchPreviewPlaceholder]] = [:]
        for placeholder in preview.placeholders {
            if map[placeholder.name] == nil { order.append(placeholder.name) }
            map[placeholder.name, default: []].append(placeholder)
        }
        return order.map { name in
            let items = map[name]!
            return PlaceholderGroup(name: name,
                                    displayName: name.replacingOccurrences(of: "\n", with: " "),
                                    color: items[0].color,
                                    occurrences: items)
        }
    }

    private var placeholderPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("占位符替换").font(.headline)
                Spacer()
                Text("\(placeholderGroups.count) 个 · \(preview.placeholders.count) 处")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            Divider()

            if placeholderGroups.isEmpty {
                ContentUnavailableView("没有占位符", systemImage: "text.badge.xmark")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(placeholderGroups) { group in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(color(hex: group.color))
                                        .frame(width: 7, height: 7)
                                    Text("【\(group.displayName)】")
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(group.positions)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                TextField("替换内容", text: editBinding(for: group.name))
                                    .textFieldStyle(.roundedBorder)
                                if let edited = edits[group.name], !edited.isEmpty, edited != group.name {
                                    Text("预览中显示为【\(edited)】")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
                        }

                        Text("修改后左侧预览会实时更新；同名占位符会一起替换。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 2)
                    }
                    .padding(10)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func editBinding(for name: String) -> Binding<String> {
        Binding(
            get: { edits[name] ?? name },
            set: { value in
                if value == name {
                    edits.removeValue(forKey: name)
                } else {
                    edits[name] = value
                }
            }
        )
    }

    // MARK: - 操作

    private func copyPreview() {
        let current = model.workbench.preview(palette: model.placeholderPalette, edits: edits)
        model.copy(current.text)
        copied = true
        copyTask?.cancel()
        copyTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1500))
            if !Task.isCancelled { copied = false }
        }
    }

    private func prepareSave() {
        let current = model.workbench.preview(palette: model.placeholderPalette, edits: edits)
        pendingSaveBody = current.text
        pendingSaveStyles = current.styles
        showSave = true
    }

    private var saveSheet: some View {
        WorkbenchPreviewSaveSheet(model: model,
                                  promptBody: pendingSaveBody,
                                  promptStyles: pendingSaveStyles,
                                  defaultFolderID: model.folderID) { _ in
            showSave = false
            DispatchQueue.main.async { onClose() }
        }
    }
}

// MARK: - 另存为新提示词

private struct WorkbenchPreviewSaveSheet: View {
    @ObservedObject var model: LibraryViewModel
    let promptBody: String
    let promptStyles: [PlaceholderStyle]
    let defaultFolderID: Int?
    let onSaved: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = "拼接提示词"
    @State private var tags = ""
    @State private var folderID: Int?
    @State private var initialized = false
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("保存为新提示词").font(.headline)
            TextField("标题", text: $title)
            TextField("标签，用英文逗号分隔", text: $tags)
            Picker("文件夹", selection: $folderID) {
                Text("未分类").tag(Int?.none)
                ForEach(activeFolders) { folder in
                    Text(folder.name).tag(Optional(folder.id))
                }
            }
            if let errorText {
                Text(LocalizedStringKey(errorText))
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            guard !initialized else { return }
            initialized = true
            folderID = defaultFolderID
        }
    }

    private var activeFolders: [Folder] {
        model.store.folders.filter { $0.deletedAt == nil }
    }

    private func save() {
        guard let id = model.saveWorkbenchPreviewAsPrompt(title: title,
                                                          tags: tags,
                                                          folderID: folderID,
                                                          body: promptBody,
                                                          styles: promptStyles) else {
            errorText = model.errorMessage
            model.errorMessage = nil
            return
        }
        onSaved(id)
    }
}

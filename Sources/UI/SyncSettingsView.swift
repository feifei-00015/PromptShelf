import AppKit
import SwiftUI

struct SyncSettingsView: View {
    @ObservedObject var model: LibraryViewModel
    @State private var channels: [SyncChannel] = []
    @State private var active: SyncChannel?
    @State private var items: [SyncIncoming] = []
    @State private var kind = "cloud"
    @State private var path = ""
    @State private var message = ""
    @State private var remoteChoices: [String: Set<String>] = [:]

    private var engine: SyncEngine { SyncEngine(store: model.store) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("", selection: $kind) {
                            Text("网盘").tag("cloud")
                            Text("Tailscale").tag("tailscale")
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .onChange(of: kind) { _, value in
                            path = channels.first(where: { $0.kind == value })?.path ?? ""
                        }
                        if kind == "cloud" {
                            HStack(spacing: 0) {
                                providerLogo("百度网盘", icon: "SyncBaidu")
                                providerLogo("坚果云", icon: "SyncJianguoyun")
                                providerLogo("OneDrive", icon: "SyncOneDrive")
                                providerLogo("Dropbox", icon: "SyncDropbox")
                                providerLogo("Google Drive", icon: "SyncGoogleDrive")
                                providerLogo("iCloud Drive", icon: "SyncICloud")
                            }
                        }
                        HStack {
                            TextField("选择本地目录", text: $path)
                                .textFieldStyle(.roundedBorder)
                            Circle()
                                .fill(statusColor)
                                .frame(width: 10, height: 10)
                                .help(statusText)
                                .accessibilityLabel(statusText)
                            Button("选择") { chooseDirectory() }
                        }
                        HStack {
                            Button("启用此目录") { perform { active = try engine.configure(kind: kind, path: path); try refresh() } }
                                .disabled(path.isEmpty)
                            if active != nil {
                                Button("暂停") { perform { try engine.deactivate(); try refresh() } }
                            }
                            Spacer()
                            Button("立即检查") {
                                perform {
                                    let result = try engine.scanV2()
                                    message = "已发布 \(result.sent) 项，收到 \(result.received) 项"
                                    try refresh()
                                }
                            }
                            .disabled(active == nil)
                        }
                        if channels.count > 1 {
                            ForEach(channels) { channel in
                                Button("切换到 \(channel.kind == "tailscale" ? "Tailscale" : "网盘")：\(channel.path)") {
                                    perform { active = try engine.configure(kind: channel.kind, path: channel.path); try refresh() }
                                }
                                .font(.caption)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("同步文件夹").font(.title2.weight(.bold))
                }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
                if let syncMessage = model.syncMessage { Text(syncMessage).font(.caption).foregroundStyle(.red) }
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        if items.isEmpty {
                            Text("暂无").foregroundStyle(.secondary)
                        }
                        ForEach(items) { item in incomingCard(item) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("待处理与异常").font(.title2.weight(.bold))
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { try? refresh() }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            items = (try? engine.incomingV2()) ?? items
            model.syncHasAttention = items.contains { $0.status == "conflict" || $0.status == "error" }
        }
    }

    private func providerLogo(_ name: String, icon: String) -> some View {
        Group {
            if let url = Bundle.main.url(forResource: icon, withExtension: "png"),
               let image = NSImage(contentsOf: url) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 26, height: 26)
            }
        }
        .frame(maxWidth: .infinity)
        .help(name)
        .accessibilityLabel(name)
    }

    private var displayedStatus: SyncFolderStatus? {
        guard !path.isEmpty else { return nil }
        if active?.kind == kind && active?.path == path { return model.syncStatus }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue ? .yellow : .red
    }

    private var statusColor: Color {
        switch displayedStatus {
        case .green: .green
        case .yellow: .yellow
        case .red: .red
        case nil: .secondary
        }
    }

    private var statusText: String {
        switch displayedStatus {
        case .green: "本机目录可读写，同步检查正常；未验证远端状态"
        case .yellow: "目录可访问，同步尚未就绪"
        case .red: "同步目录或协议无效"
        case nil: "尚未选择目录"
        }
    }

    private func incomingCard(_ item: SyncIncoming) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: item.status == "error" ? "exclamationmark.triangle.fill" : item.status == "conflict" ? "exclamationmark.circle.fill" : "arrow.down.circle")
                    .foregroundStyle(item.status == "error" ? .red : item.status == "conflict" ? .orange : .secondary)
                Text(cardHeading(item)).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            }
            Text("位置：\(cardLocation(item))")
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            Text(cardExplanation(item)).font(.caption).fixedSize(horizontal: false, vertical: true)
            if item.status == "error" {
                Button("重新检查") {
                    perform { _ = try engine.scanV2(); try refresh() }
                }
            } else if item.status != "waiting" {
                ForEach(item.conflicts, id: \.self) { field in
                    fieldComparison(item, field: field)
                }
                if item.conflicts.isEmpty {
                    Text("本机：\(summary(item.local, kind: item.kind))")
                        .font(.caption2).lineLimit(4).textSelection(.enabled)
                    Text("另一台设备：\(summary(item.remote, kind: item.kind))")
                        .font(.caption2).lineLimit(4).textSelection(.enabled)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Button(item.status == "conflict" ? (item.conflicts.isEmpty ? "确认合并结果" : "确认所选内容") : "接收此变更") {
                        perform {
                            if item.kind == "prompt" && item.remote == nil && !model.sessions.isEmpty {
                                throw StoreError.invalidInput("请先关闭编辑窗格，再确认另一台设备的删除")
                            }
                            if model.sessions.contains(where: { $0.hasChanges || $0.metadataChanged }) {
                                throw StoreError.invalidInput("请先暂存或关闭正在编辑的提示词，再确认另一台设备的变更")
                            }
                            let editingSessions = Set(model.sessions.filter { $0.isEditingDraft && !$0.isComparingRevision }.map(\.id))
                            try engine.apply(item.id, remoteFields: remoteChoices[item.id] ?? [])
                            if item.kind == "prompt" || item.kind == "graph" {
                                for session in model.sessions {
                                    try session.refreshAfterSync(wasEditingDraft: editingSessions.contains(session.id))
                                }
                            }
                            try refresh()
                        }
                    }
                    Button("保留本机，忽略这次变更") { perform { try engine.reject(item.id); try refresh() } }
                }
            }
            if item.status == "error" || item.status == "conflict" {
                DisclosureGroup("技术详情") {
                    Text(item.reason.isEmpty ? "无附加信息" : item.reason)
                    if item.kind == "graph" && !item.conflicts.isEmpty {
                        Text("版本对象：\(item.conflicts.joined(separator: "、"))")
                    }
                    if item.status == "error" { Text("变更编号：\(item.id)") }
                }
                .font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    private func fieldComparison(_ item: SyncIncoming, field: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(fieldName(field, kind: item.kind)).font(.caption.weight(.semibold))
            Text("本机：\(fieldValue(item.local, field: field, kind: item.kind))")
                .font(.caption2).lineLimit(4).textSelection(.enabled)
            Text("另一台设备：\(fieldValue(item.remote, field: field, kind: item.kind))")
                .font(.caption2).lineLimit(4).textSelection(.enabled)
            if (item.local?[field]?.count ?? 0) > 160 || (item.remote?[field]?.count ?? 0) > 160 {
                DisclosureGroup("查看完整内容") {
                    Text("本机：\(fieldValue(item.local, field: field, kind: item.kind))")
                    Text("另一台设备：\(fieldValue(item.remote, field: field, kind: item.kind))")
                }
                .font(.caption2).textSelection(.enabled)
            }
            Picker("保留", selection: choice(item.id, field: field)) {
                Text("本机").tag(false)
                Text("另一台设备").tag(true)
            }
            .pickerStyle(.segmented)
            DisclosureGroup("修改前") {
                Text(fieldValue(item.base, field: field, kind: item.kind))
                    .textSelection(.enabled)
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
    }

    private func cardHeading(_ item: SyncIncoming) -> String {
        if item.status == "error" { return "同步文件无法处理" }
        let name = displayName(item)
        if item.status == "waiting" { return "《\(name)》正在等待前置变更" }
        if item.status == "ready" { return "《\(name)》有待接收的变更" }
        if item.conflicts.count == 1 {
            return "《\(name)》的\(fieldName(item.conflicts[0], kind: item.kind))需要选择"
        }
        return "《\(name)》的\(item.kind == "graph" ? "版本树" : "修改")需要确认"
    }

    private func cardExplanation(_ item: SyncIncoming) -> String {
        if item.status == "error" {
            if item.reason.contains("校验") { return "收到的同步文件未通过校验。请确认另一台设备或网盘已完成同步，再重新检查。" }
            if item.reason.contains("协议") || item.reason.contains("通道") { return "同步文件与当前连接不匹配。请确认两台设备选择了同一个同步文件夹。" }
            return "共享目录中的一项变更无法读取。请重新检查；具体原因见技术详情。"
        }
        if item.status == "waiting" {
            return item.kind == "graph"
                ? "对应的提示词或前一条版本变更尚未到达，完成后会自动继续。"
                : "所属文件夹或更早的变更尚未到达，完成后会自动继续。"
        }
        if item.status == "ready" { return "另一台设备有一项新变更，确认后会写入本机。" }
        if item.conflicts.contains("删除") {
            return item.remote == nil
                ? "另一台设备删除了此项，本机仍保留或修改了它。请选择保留还是删除。"
                : "本机删除了此项，另一台设备仍保留或修改了它。请选择保留哪一边。"
        }
        if !item.conflicts.isEmpty {
            let names = item.conflicts.map { fieldName($0, kind: item.kind) }.joined(separator: "、")
            return "本机和另一台设备都修改了\(names)。请比较后选择保留的内容。"
        }
        if item.kind == "graph" {
            return item.reason.contains("草稿")
                ? "本机草稿与另一台设备的版本树不是从同一内容开始修改，请核对后确认合并结果。"
                : "两台设备从不同的版本修改了版本树，请核对后确认合并结果。"
        }
        if item.reason.contains("版本树") {
            return "本机版本树与另一台设备这次修改的起点不同，请核对后确认合并结果。"
        }
        let local = changedFields(item.local, from: item.base, kind: item.kind)
        let remote = changedFields(item.remote, from: item.base, kind: item.kind)
        if !local.isEmpty && !remote.isEmpty {
            return "本机修改了\(local)，另一台设备修改了\(remote)。请确认合并结果。"
        }
        return "两台设备的修改起点不同，请核对后确认合并结果。"
    }

    private func changedFields(_ value: [String: String]?, from base: [String: String]?, kind: String) -> String {
        guard let value, let base else { return "" }
        return Set(value.keys).union(base.keys).sorted()
            .filter { value[$0] != base[$0] }
            .map { fieldName($0, kind: kind) }
            .joined(separator: "、")
    }

    private func fieldName(_ field: String, kind: String) -> String {
        if kind == "graph" { return graphObjectName(field) }
        switch field {
        case "name": return "名称"
        case "title": return "标题"
        case "body": return "正文"
        case "tags": return "标签"
        case "summary": return "简介"
        case "author": return "作者"
        case "folder", "parent": return "所在文件夹"
        case "styles": return "占位符样式"
        case "deleted", "删除": return "删除状态"
        case "trashFolder", "trashRoot": return "原文件夹"
        default: return "其他设置"
        }
    }

    private func graphObjectName(_ object: String) -> String {
        if let id = localID(kind: "revision", object: object),
           let row = try? model.store.database.query("SELECT COALESCE(version_name, ''), number FROM revisions WHERE id = ?", [String(id)], map: { ($0.text(0), $0.int(1)) }).first {
            return row.0.isEmpty ? "第 \(row.1) 版" : "版本「\(row.0)」"
        }
        return localID(kind: "fold", object: object) == nil ? "版本节点" : "折叠区间"
    }

    private func fieldValue(_ value: [String: String]?, field: String, kind: String) -> String {
        if field == "删除" { return value == nil ? "已删除" : "保留" }
        if field == "deleted" { return value?[field].flatMap { $0.isEmpty ? nil : $0 } == nil ? "未移入垃圾桶" : "已移入垃圾桶" }
        if ["folder", "parent", "trashFolder", "trashRoot"].contains(field), let reference = value?[field], !reference.isEmpty {
            return localID(kind: "folder", object: reference).flatMap { id in model.store.folders.first(where: { $0.id == id })?.name }
                ?? "尚未同步的文件夹"
        }
        return preview(value?[field])
    }

    private func summary(_ value: [String: String]?, kind: String) -> String {
        guard let value else { return "已删除" }
        if kind == "graph" { return value["body"] ?? "版本树已修改" }
        if kind == "folder" { return value["name"] ?? "文件夹已修改" }
        return [value["title"], value["body"]].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func displayName(_ item: SyncIncoming) -> String {
        let kind = item.kind == "graph" ? "prompt" : item.kind
        if let id = localID(kind: kind, object: item.object) {
            if kind == "prompt", let prompt = model.store.prompts.first(where: { $0.id == id }) { return prompt.title }
            if kind == "folder", let folder = model.store.folders.first(where: { $0.id == id }) { return folder.name }
        }
        return item.kind == "graph" ? "提示词" : item.title
    }

    private func cardLocation(_ item: SyncIncoming) -> String {
        if item.status == "error" { return "同步文件夹 → 变更文件" }
        let kind = item.kind == "graph" ? "prompt" : item.kind
        let id = localID(kind: kind, object: item.object)
        if item.kind == "graph" && id == nil { return "对应提示词尚未同步 → 版本树" }
        let folderID: Int?
        if kind == "prompt" {
            folderID = id.flatMap { promptID in model.store.prompts.first(where: { $0.id == promptID })?.folderID }
                ?? item.remote?["folder"].flatMap { localID(kind: "folder", object: $0) }
        } else {
            folderID = id
        }
        if kind == "prompt", folderID == nil,
           let reference = item.remote?["folder"], !reference.isEmpty {
            return "所属文件夹尚未同步 → \(displayName(item))"
        }
        let path = folderPath(folderID)
        if kind == "folder" { return folderID == nil ? displayName(item) : path }
        return "\(path) → \(displayName(item))\(item.kind == "graph" ? " → 版本树" : "")"
    }

    private func folderPath(_ id: Int?) -> String {
        var current = id
        var names: [String] = []
        var visited = Set<Int>()
        while let id = current, visited.insert(id).inserted,
              let folder = model.store.folders.first(where: { $0.id == id }) {
            names.insert(folder.name, at: 0)
            current = folder.parentID
        }
        return names.isEmpty ? "根目录" : names.joined(separator: " → ")
    }

    private func localID(kind: String, object: String) -> Int? {
        (try? model.store.database.query("SELECT local_id FROM sync_objects WHERE kind = ? AND object_id = ?", [kind, object], map: { $0.int(0) }))?.first
    }

    private func choice(_ id: String, field: String) -> Binding<Bool> {
        Binding(get: { remoteChoices[id]?.contains(field) ?? false }, set: { value in
            if value { remoteChoices[id, default: []].insert(field) }
            else { remoteChoices[id, default: []].remove(field) }
        })
    }

    private func preview(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "（空）" }
        return value
    }

    private func chooseDirectory() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        if picker.runModal() == .OK, let url = picker.url { path = url.path }
    }

    private func refresh() throws {
        channels = try engine.channels()
        active = try engine.activeChannel()
        items = try engine.incomingV2()
        if path.isEmpty { path = channels.first(where: { $0.kind == kind })?.path ?? "" }
        model.syncHasAttention = items.contains { $0.status == "conflict" || $0.status == "error" }
        model.syncStatus = active.map { engine.folderStatus($0) }
    }

    private func perform(_ body: () throws -> Void) {
        do { try body() }
        catch { message = error.localizedDescription }
    }
}

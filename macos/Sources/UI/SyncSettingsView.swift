import AppKit
import SwiftUI

struct SyncSettingsView: View {
    @ObservedObject var model: LibraryViewModel
    @State private var active: SyncChannel?
    @State private var items: [SyncIncoming] = []
    @State private var path = ""
    @State private var message = ""
    @State private var notice = ""
    @State private var failedPath = false
    @State private var configuring = false
    @State private var remoteChoices: [String: Set<String>] = [:]
    @State private var snapshots: [FullSnapshotInfo] = []
    @State private var confirmUpload = false
    @State private var confirmApply = false

    private var engine: SyncEngine { SyncEngine(store: model.store) }
    private var actionableItems: [SyncIncoming] { items.filter { $0.status == "conflict" || $0.status == "error" } }
    private var waitingItems: [SyncIncoming] { items.filter { $0.status == "waiting" } }
    private var readyItems: [SyncIncoming] { items.filter { $0.status == "ready" } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 0) {
                            providerLogo("百度网盘", icon: "SyncBaidu")
                            providerLogo("坚果云", icon: "SyncJianguoyun")
                            providerLogo("OneDrive", icon: "SyncOneDrive")
                            providerLogo("Dropbox", icon: "SyncDropbox")
                            providerLogo("Google Drive", icon: "SyncGoogleDrive")
                            providerLogo("iCloud Drive", icon: "SyncICloud")
                            providerLogo("Syncthing", icon: "SyncSyncthing")
                        }
                        HStack(spacing: 8) {
                            Button("选择文件夹…") { chooseDirectory() }
                                .disabled(configuring)
                            Button("立即检查") { model.retrySyncNow() }
                                .disabled(active == nil || configuring)
                                .help("检查已保存的本机变更和已到达共享目录的远端变更；传输由同步软件负责")
                        }
                        HStack(spacing: 8) {
                            Text(path.isEmpty ? "尚未选择目录" : path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(path)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Circle()
                                .fill(statusColor)
                                .frame(width: 10, height: 10)
                                .help(statusText)
                                .accessibilityLabel(statusText)
                        }
                        HStack(spacing: 8) {
                            Button("全量同步到本机") { confirmApply = true }
                                .disabled(snapshots.isEmpty || configuring)
                            Button("上传全部提示词") { confirmUpload = true }
                                .disabled(active == nil || configuring)
                        }
                        if let latest = snapshots.first {
                            Text(snapshotLabel(latest)).font(.caption).foregroundStyle(.secondary)
                        }
                        if model.syncPendingSnapshot != nil {
                            Text("有可用完整快照，请确认是否覆盖本机。")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if !notice.isEmpty { Text(notice).font(.caption).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("同步文件夹").font(.system(size: 22, weight: .semibold))
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.red) }
                        if let syncMessage = model.syncMessage {
                            Text(syncMessage).font(.caption).foregroundStyle(.red)
                            Button("重新检查") { model.retrySyncNow() }
                        }
                        if actionableItems.isEmpty && message.isEmpty && model.syncMessage == nil {
                            Text("暂无需要处理").foregroundStyle(.secondary)
                        }
                        ForEach(actionableItems) { item in incomingCard(item) }
                        if !waitingItems.isEmpty {
                            DisclosureGroup(AppLocalization.format("等待传输：%lld 项", waitingItems.count)) {
                                ForEach(waitingItems) { item in incomingCard(item) }
                            }
                        }
                        if !readyItems.isEmpty {
                            DisclosureGroup(AppLocalization.format("等待自动接收：%lld 项", readyItems.count)) {
                                ForEach(readyItems) { item in incomingCard(item) }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("待处理与异常").font(.system(size: 22, weight: .semibold))
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { try? refresh() }
        .onReceive(model.$syncIncoming) { items = $0 }
        .onReceive(model.$syncPendingSnapshot) { pending in
            if let pending, snapshots.first?.id != pending.id { snapshots = [pending] }
        }
        .confirmationDialog("上传全部提示词？", isPresented: $confirmUpload, titleVisibility: .visible) {
            Button("上传完整快照") {
                perform {
                    let item = try model.publishFullSnapshot()
                    notice = AppLocalization.format("已上传 %lld 条提示词到本机共享文件夹；请在另一台设备确认覆盖。", item.prompts)
                    try refresh()
                }
            }
        } message: {
            Text("将以本机全部提示词和版本树生成完整快照。另一台设备需要确认后才会覆盖。")
        }
        .confirmationDialog("用完整快照覆盖本机？", isPresented: $confirmApply, titleVisibility: .visible) {
            Button("覆盖本机", role: .destructive) {
                perform {
                    guard let latest = snapshots.first else { return }
                    _ = try model.applyFullSnapshot(latest.id)
                    notice = AppLocalization.string("本机已与最新完整快照对齐。")
                    try refresh()
                }
            }
        } message: {
            if let item = snapshots.first {
                Text(snapshotLabel(item) + "。" + AppLocalization.format("将以 %@ 上传的 %lld 条提示词和 %lld 个版本覆盖本机全部内容。本机独有内容会删除，应用内无法撤销。",
                                                               item.name.isEmpty ? String(item.device.prefix(8)) : item.name, item.prompts, item.revisions))
            }
        }
    }

    private func snapshotLabel(_ item: FullSnapshotInfo) -> String {
        let date = Date(timeIntervalSince1970: Double(item.createdAt) / 1000)
        let name = item.name.isEmpty ? String(item.device.prefix(8)) : item.name
        return AppLocalization.format("%@ · %@ · %lld 条提示词", name,
                                      date.formatted(date: .numeric, time: .shortened), item.prompts)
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
        .accessibilityLabel(name)
    }

    private var displayedStatus: SyncFolderStatus? {
        guard !path.isEmpty else { return nil }
        if failedPath { return .red }
        if active?.path == path { return model.syncStatus }
        return .yellow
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
                    model.retrySyncNow()
                }
            } else if item.status != "waiting" {
                ForEach(item.conflicts, id: \.self) { field in
                    fieldComparison(item, field: field)
                }
                if item.conflicts.isEmpty {
                    DisclosureGroup("查看完整内容") {
                        Text("本机：\(summary(item.local, kind: item.kind))")
                        Text("另一台设备：\(summary(item.remote, kind: item.kind))")
                    }
                    .font(.caption2).textSelection(.enabled)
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
        if picker.runModal() == .OK, let url = picker.url {
            let selectedPath = url.path
            let kind = active?.kind ?? "cloud"
            let databaseURL = model.store.database.url
            path = selectedPath
            message = ""
            failedPath = false
            configuring = true
            DispatchQueue.global(qos: .utility).async {
                let result = Result { try SyncEngine(store: LibraryStore(databaseURL: databaseURL))
                    .configure(kind: kind, path: selectedPath) }
                DispatchQueue.main.async {
                    configuring = false
                    switch result {
                    case .success(let channel):
                        active = channel
                        model.syncIncoming = []
                        model.syncHasAttention = false
                        model.syncStatus = .yellow
                        model.syncMessage = nil
                        model.retrySyncNow()
                    case .failure(let error):
                        message = error.localizedDescription
                        failedPath = true
                    }
                }
            }
        }
    }

    private func refresh() throws {
        active = try engine.activeChannel()
        path = active?.path ?? ""
        items = model.syncIncoming
        snapshots = try FullSnapshotSync(store: model.store).available()
    }

    private func perform(_ body: () throws -> Void) {
        do { try body() }
        catch { message = error.localizedDescription }
    }
}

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
    @State private var snapshots: [FullSnapshotInfo] = []
    @State private var confirmUpload = false
    @State private var confirmApply = false
    @State private var confirmMailboxRemote = false
    @State private var mailboxRemoteItem: SyncIncoming?
    @State private var pendingExpanded = false
    @State private var localDeviceID = ""

    private var engine: SyncEngine { SyncEngine(store: model.store) }
    private var actionableItems: [SyncIncoming] { items.filter { $0.status == "conflict" || $0.status == "error" } }
    private var remoteSnapshot: FullSnapshotInfo? {
        guard !localDeviceID.isEmpty else { return nil }
        return snapshots.first { $0.device != localDeviceID }
    }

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
                        Toggle("启动同步", isOn: Binding(get: { model.syncEnabled }, set: { enabled in
                            model.setSyncEnabled(enabled)
                            if enabled { try? refresh() }
                            else { snapshots = []; items = []; notice = ""; message = "" }
                        }))
                            .font(.callout.weight(.semibold))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        HStack(spacing: 8) {
                            Button("选择文件夹…") { chooseDirectory() }
                                .disabled(!model.syncEnabled || configuring)
                            Button("立即检查") { model.retrySyncNow() }
                                .disabled(!model.syncEnabled || active == nil || configuring)
                                .help("检查已保存的本机变更和已到达共享目录的远端变更；传输由同步软件负责")
                        }
                        HStack(spacing: 8) {
                            Text(path.isEmpty ? "尚未选择目录" : path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .help(path)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Circle()
                                .fill(statusColor)
                                .frame(width: 10, height: 10)
                                .help(statusText)
                                .accessibilityLabel(statusText)
                        }
                        HStack(spacing: 8) {
                            Button("上传提示词") { confirmUpload = true }
                                .disabled(!model.syncEnabled || active == nil || configuring)
                            Button("抓取远端提示词") { confirmApply = true }
                                .disabled(!model.syncEnabled || remoteSnapshot == nil || configuring)
                        }
                        Text(AppLocalization.string("最近完整快照") + "：" +
                             (snapshots.first.map(snapshotLabel) ?? AppLocalization.string("暂无")))
                            .font(.caption).foregroundStyle(.secondary)
                        if model.syncPendingSnapshot != nil {
                            Text("有可用完整快照，请确认是否覆盖本机。")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if !notice.isEmpty { Text(notice).font(.caption).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("同步文件夹").font(.callout.weight(.semibold))
                }
                DisclosureGroup(isExpanded: $pendingExpanded) {
                    VStack(alignment: .leading, spacing: 8) {
                        if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.red) }
                        if let syncMessage = model.syncMessage {
                            Text(syncMessage).font(.caption).foregroundStyle(.red)
                            Button("重新检查") { model.retrySyncNow() }
                        }
                        if actionableItems.isEmpty && message.isEmpty && model.syncMessage == nil {
                            Text("暂无需要处理").foregroundStyle(.secondary)
                        }
                        ForEach(actionableItems) { item in mailboxCard(item) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    HStack {
                        Text("待处理与异常").font(.callout.weight(.semibold))
                        if !actionableItems.isEmpty || !message.isEmpty || model.syncMessage != nil {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundStyle(.red)
                                .accessibilityLabel("有待处理的同步异常")
                        }
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { try? refresh() }
        .onReceive(model.$syncIncoming) { items = model.syncEnabled ? $0 : [] }
        .onReceive(model.$syncPendingSnapshot) { pending in
            if model.syncEnabled, let pending, snapshots.first?.id != pending.id { snapshots = [pending] }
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
                    guard let latest = remoteSnapshot else { return }
                    _ = try model.applyFullSnapshot(latest.id)
                    notice = AppLocalization.string("本机已与最新完整快照对齐。")
                    try refresh()
                }
            }
        } message: {
            if let item = remoteSnapshot {
                Text(snapshotLabel(item) + "。" + AppLocalization.format("将以 %@ 上传的 %lld 条提示词和 %lld 个版本覆盖本机全部内容。本机独有内容会删除，应用内无法撤销。",
                                                               item.name.isEmpty ? String(item.device.prefix(8)) : item.name, item.prompts, item.revisions))
            }
        }
        .confirmationDialog("使用另一台设备整份内容？", isPresented: $confirmMailboxRemote, titleVisibility: .visible) {
            Button("使用另一台设备整份内容", role: .destructive) {
                if let item = mailboxRemoteItem { resolveMailbox(item, remote: true) }
                mailboxRemoteItem = nil
            }
            Button("取消", role: .cancel) { mailboxRemoteItem = nil }
        } message: {
            Text("本机此提示词的当前内容和版本树将被另一台设备的完整版本替换。")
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
        guard model.syncEnabled else { return nil }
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
        if !model.syncEnabled { return "同步已关闭" }
        return switch displayedStatus {
        case .green: "本机目录可读写，同步检查正常；未验证远端状态"
        case .yellow: "目录可访问，同步尚未就绪"
        case .red: "同步目录或协议无效"
        case nil: "尚未选择目录"
        }
    }

    private func mailboxCard(_ item: SyncIncoming) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.status == "error" ? AppLocalization.string("同步快照无法处理")
                 : AppLocalization.format("《%@》需要选择完整版本", displayName(item)))
                .font(.subheadline.weight(.semibold))
            Text("位置：\(cardLocation(item))").font(.caption).foregroundStyle(.secondary)
            if item.status == "error" {
                Text(item.reason).font(.caption).foregroundStyle(.red)
                Button("重新检查") { model.retrySyncNow() }
            } else if item.status == "conflict" {
                let source = item.deviceName.isEmpty ? String(item.device.prefix(8)) : item.deviceName
                let date = Date(timeIntervalSince1970: Double(item.savedAt) / 1000)
                Text("另一台设备：\(source) · \(date.formatted(date: .numeric, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 8) {
                    mailboxVersion("本机", fields: item.local, versions: item.localVersions, details: item.localRevisionPreview)
                    mailboxVersion("另一台设备", fields: item.remote, versions: item.remoteVersions, details: item.remoteRevisionPreview)
                }
                HStack(spacing: 8) {
                    Button("保留本机整份内容") { resolveMailbox(item, remote: false) }
                    Button("使用另一台设备整份内容", role: .destructive) {
                        mailboxRemoteItem = item
                        confirmMailboxRemote = true
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    private func mailboxVersion(_ label: String, fields: [String: String]?, versions: Int, details: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption.weight(.semibold))
            Text(fields?["title"] ?? fields?["name"] ?? "已删除").font(.caption.weight(.medium))
            Text(fields?["body"] ?? "").font(.caption).lineLimit(5).textSelection(.enabled)
            Text(AppLocalization.format("%lld 个版本节点", versions)).font(.caption2).foregroundStyle(.secondary)
            DisclosureGroup("查看完整内容与版本") {
                Text((fields?["body"] ?? "已删除") + (details.isEmpty ? "" : "\n\n" + details))
                    .font(.caption2).textSelection(.enabled)
            }
            .font(.caption2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
    }

    private func resolveMailbox(_ item: SyncIncoming, remote: Bool) {
        perform {
            if model.sessions.contains(where: { $0.hasChanges || $0.metadataChanged }) {
                throw StoreError.invalidInput("请先暂存或关闭正在编辑的提示词，再选择完整版本")
            }
            if remote && item.kind == "prompt" && item.remote == nil && !model.sessions.isEmpty {
                throw StoreError.invalidInput("请先关闭编辑窗格，再确认另一台设备的删除")
            }
            let editing = Set(model.sessions.filter { $0.isEditingDraft && !$0.isComparingRevision }.map(\.id))
            try engine.apply(item.id, remoteFields: remote ? ["snapshot"] : [])
            for session in model.sessions {
                try session.refreshAfterSync(wasEditingDraft: editing.contains(session.id))
            }
            try refresh()
        }
    }

    private func displayName(_ item: SyncIncoming) -> String {
        if let id = localID(kind: item.kind, object: item.object) {
            if item.kind == "prompt", let prompt = model.store.prompts.first(where: { $0.id == id }) { return prompt.title }
            if item.kind == "folder", let folder = model.store.folders.first(where: { $0.id == id }) { return folder.name }
        }
        return item.title
    }

    private func cardLocation(_ item: SyncIncoming) -> String {
        if item.status == "error" { return "同步文件夹 → 快照文件" }
        let id = localID(kind: item.kind, object: item.object)
        if item.kind == "folder" { return id.map(folderPath) ?? displayName(item) }
        let folderID = id.flatMap { promptID in model.store.prompts.first(where: { $0.id == promptID })?.folderID }
            ?? item.remote?["folder"].flatMap { localID(kind: "folder", object: $0) }
        return "\(folderPath(folderID)) → \(displayName(item))"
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
        localDeviceID = active == nil ? "" : try engine.deviceID()
        items = model.syncEnabled ? model.syncIncoming : []
        snapshots = model.syncEnabled ? try FullSnapshotSync(store: model.store).available() : []
    }

    private func perform(_ body: () throws -> Void) {
        do { try body() }
        catch { message = error.localizedDescription }
    }
}

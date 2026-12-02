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
                Text("同步").font(.title3.weight(.semibold))
                Text("两台设备选择同一个共享目录。Tailscale 需要提供目录的设备在线；百度网盘、坚果云等需要本地双向同步文件夹。启用后会自动检查并发布本地改动；只读取已启用的通道。")
                    .font(.caption).foregroundStyle(.secondary)

                GroupBox("同步通道") {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("方式", selection: $kind) {
                            Text("第三方同步软件").tag("cloud")
                            Text("Tailscale 共享目录").tag("tailscale")
                        }
                        HStack {
                            TextField("选择本地目录", text: $path)
                                .textFieldStyle(.roundedBorder)
                            Button("选择") { chooseDirectory() }
                        }
                        HStack {
                            Button("启用此目录") { perform { active = try engine.configure(kind: kind, path: path); try refresh() } }
                                .disabled(path.isEmpty)
                            if active != nil {
                                Button("暂停") { perform { try engine.deactivate(); try refresh() } }
                            }
                        }
                        if let active {
                            Text("当前：\(active.kind == "tailscale" ? "Tailscale" : "第三方同步软件") · \(active.path)")
                                .font(.caption2).textSelection(.enabled)
                        } else {
                            Text("当前未启用同步").font(.caption2).foregroundStyle(.secondary)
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
                }

                HStack {
                    Button("立即检查") {
                        perform {
                            let result = try engine.scanV2()
                            message = "已发布 \(result.sent) 项，收到 \(result.received) 项"
                            try refresh()
                        }
                    }
                    .disabled(active == nil)
                    Spacer()
                    Button("刷新列表") { perform { try refresh() } }
                }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
                if let syncMessage = model.syncMessage { Text(syncMessage).font(.caption).foregroundStyle(.red) }

                Text("待处理与异常").font(.headline)
                if items.isEmpty {
                    Text("没有待处理的远端变更").foregroundStyle(.secondary)
                }
                ForEach(items) { item in
                    incomingCard(item)
                }
                Text("沿同一修改链的变更会自动接收；双方都修改时需确认，包含不同字段或不同版本节点。工作台和快捷球仍只保存在本机。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { try? refresh() }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            items = (try? engine.incomingV2()) ?? items
        }
    }

    private func incomingCard(_ item: SyncIncoming) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: item.status == "error" ? "exclamationmark.triangle" : item.status == "conflict" ? "arrow.triangle.2.circlepath" : "arrow.down.circle")
                Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Spacer()
                Text(item.status == "error" ? "异常" : item.status == "waiting" ? "等待前置变更" : item.status == "conflict" ? "冲突" : "待确认")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if item.status == "error" || item.status == "waiting" {
                Text(item.reason).font(.caption).foregroundStyle(.red)
            } else {
                if item.status == "conflict" && !item.reason.isEmpty {
                    Text(item.reason).font(.caption).foregroundStyle(.orange)
                }
                ForEach(item.conflicts, id: \.self) { field in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.kind == "graph" ? "版本对象 \(field.prefix(8))" : field).font(.caption.weight(.medium))
                        Text("共同起点：\(preview(item.base?[field]))")
                            .font(.caption2).lineLimit(4).textSelection(.enabled)
                        Text("本地：\(preview(item.local?[field]))")
                            .font(.caption2).lineLimit(4).textSelection(.enabled)
                        Text("远端：\(preview(item.remote?[field]))")
                            .font(.caption2).lineLimit(4).textSelection(.enabled)
                        Picker("采用", selection: choice(item.id, field: field)) {
                            Text("本地").tag(false)
                            Text("远端").tag(true)
                        }
                        .pickerStyle(.segmented)
                    }
                }
                if item.conflicts.isEmpty {
                    if item.status == "conflict" {
                        Text("本地：\(preview(item.local?["body"] ?? item.local?["name"] ?? item.local?["title"]))")
                            .font(.caption2).lineLimit(4).textSelection(.enabled)
                    }
                    Text("远端：\(preview(item.remote?["body"] ?? item.remote?["name"] ?? item.remote?["title"]))")
                        .font(.caption2).lineLimit(4).textSelection(.enabled)
                }
                HStack {
                    Button("应用结果") {
                        perform {
                            if item.kind == "prompt" && item.remote == nil && !model.sessions.isEmpty {
                                throw StoreError.invalidInput("请先关闭编辑窗格，再应用远端删除")
                            }
                            if item.kind == "prompt" && model.sessions.contains(where: { $0.hasChanges || $0.metadataChanged }) {
                                throw StoreError.invalidInput("请先暂存或关闭正在编辑的提示词，再应用远端变更")
                            }
                            try engine.apply(item.id, remoteFields: remoteChoices[item.id] ?? [])
                            if item.kind == "prompt" || item.kind == "graph" {
                                for session in model.sessions {
                                    if item.kind == "prompt" { session.refreshDraftFields() }
                                    try session.loadGraph()
                                }
                            }
                            try refresh()
                        }
                    }
                    Button("拒绝整项") { perform { try engine.reject(item.id); try refresh() } }
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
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
        if let active { kind = active.kind; path = active.path }
    }

    private func perform(_ body: () throws -> Void) {
        do { try body() }
        catch { message = error.localizedDescription }
    }
}

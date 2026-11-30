import AppKit
import SwiftUI

// MARK: - 栏位状态

enum QuickBallSlotState {
    case empty
    case assigned(Prompt)
    /// 栏位里记着提示词，但提示词已经被永久删除。
    case missing
}

/// 10 个栏位共用一条从琥珀到靛蓝的阶梯色带，序号越大颜色越深，
/// 既能让每张卡片有区分度，又不会像随机色一样显得杂乱。
enum QuickBallPalette {
    static let hexes = [
        "#E8A23A",
        "#DE8B3F",
        "#CF7548",
        "#BC6151",
        "#A7525C",
        "#8F4866",
        "#75436B",
        "#5B4269",
        "#434262",
        "#2F4258",
    ]

    static func hex(at index: Int) -> String {
        guard !hexes.isEmpty else { return "#E8A23A" }
        return hexes[((index % hexes.count) + hexes.count) % hexes.count]
    }
}

func quickBallAccent(_ index: Int) -> Color {
    Color(hex: QuickBallPalette.hex(at: index))
}

func quickBallContrast(_ index: Int) -> Color {
    contrastColor(for: QuickBallPalette.hex(at: index))
}

// MARK: - 设置页

struct QuickBallSettingsView: View {
    @ObservedObject var model: LibraryViewModel

    @State private var recording = false
    @State private var pickerSlot: Int?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                enableSection
                hotkeySection
                slotsSection
                footer
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var enableSection: some View {
        Toggle(isOn: Binding(get: { model.quickBall.enabled },
                             set: { model.setQuickBallEnabled($0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("启用快捷球").font(.callout.weight(.semibold))
                Text("关闭后快捷键不再响应，鼠标旁也不会弹出快捷球。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    private var hotkeySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("快捷键").font(.callout.weight(.semibold))
            HStack(spacing: 8) {
                Button {
                    recording.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: recording ? "record.circle" : "keyboard")
                        Group {
                            if recording {
                                Text("按下新的组合键…")
                            } else {
                                Text(verbatim: model.quickBall.hotkey.displayString)
                            }
                        }
                        .monospacedDigit()
                    }
                    .frame(minWidth: 132)
                }
                .buttonStyle(EditorActionButtonStyle(active: recording))
                .overlay {
                    QuickBallHotkeyRecorder(recording: $recording) { hotkey in
                        model.setQuickBallHotkey(hotkey)
                        recording = false
                    }
                    .allowsHitTesting(false)
                }
                .disabled(!model.quickBall.enabled)

                Button {
                    model.resetQuickBallHotkey()
                    recording = false
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.8))
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.06), in: Circle())
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!model.quickBall.enabled || model.quickBall.hotkey == .default)
                .opacity(model.quickBall.enabled && model.quickBall.hotkey != .default ? 1 : 0.35)
                .help("恢复默认")
                .accessibilityLabel("恢复默认")

                Spacer(minLength: 0)
            }
            if let error = model.quickBallHotkeyError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("点按钮后按新的组合键，需要 ⌘ / ⌃ / ⌥ 至少一个修饰键；Esc 取消。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var slotsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("快捷栏位").font(.callout.weight(.semibold))
                Spacer(minLength: 2)
                Text("\(model.quickBall.assignedCount)/\(QuickBallSettings.slotCount) 已设置")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text("点击选择，或拖动提示词到对应位置完成选择。")
                .font(.caption2)
                .foregroundStyle(.secondary)
            VStack(spacing: 4) {
                ForEach(0..<QuickBallSettings.slotCount, id: \.self) { index in
                    QuickBallSlotRow(model: model, index: index, pickerSlot: $pickerSlot)
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("召唤后：悬停选中，点卡片复制；Tab / ⇧Tab 切换，Enter 复制，数字键直接复制对应栏位。")
            Text("Esc 或点空白处关闭；复制后会把你原来的应用切回前台，直接 ⌘V 粘贴。")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - 栏位行

/// 一行栏位：点一下弹出提示词选择器，也可以把左栏的提示词直接拖进来。
private struct QuickBallSlotRow: View {
    @ObservedObject var model: LibraryViewModel
    let index: Int
    @Binding var pickerSlot: Int?
    @Environment(\.appAccent) private var appAccent

    @State private var dropTargeted = false

    private var state: QuickBallSlotState { model.quickBallSlotState(at: index) }
    private var accent: Color { quickBallAccent(index) }

    var body: some View {
        HStack(spacing: 10) {
            Text("\(index + 1)")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(quickBallContrast(index))
                .frame(width: 18, height: 18)
                .background(accent, in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(rowTitle)
                    .font(.callout)
                    .lineLimit(1)
                if dropTargeted || !rowSubtitle.isEmpty {
                    Group {
                        if dropTargeted {
                            Text("松开放入第 \(index + 1) 位")
                        } else {
                            Text(verbatim: rowSubtitle)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(dropTargeted ? appAccent : Color.secondary)
                    .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if case .assigned = state {
                Button {
                    model.clearQuickBallSlot(index)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("清空这个栏位")
            }
            Image(systemName: dropTargeted ? "arrow.down.circle.fill" : "chevron.right")
                .font(.caption2)
                .foregroundStyle(dropTargeted ? appAccent : Color.secondary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(dropTargeted ? appAccent.opacity(0.12) : Color.primary.opacity(0.045),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(appAccent, lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { pickerSlot = index }
        .help("点一下选择提示词，或从左侧资源管理器拖入")
        .dropDestination(for: String.self) { payloads, location in
            guard let promptID = payloads.compactMap(DragPayload.promptID(from:)).first else {
                return false
            }
            model.setQuickBallSlot(index, promptID: promptID)
            return true
        } isTargeted: { targeted in
            dropTargeted = targeted
        }
        .popover(isPresented: Binding(get: { pickerSlot == index },
                                      set: { if !$0, pickerSlot == index { pickerSlot = nil } }),
                 arrowEdge: .trailing) {
            QuickBallPromptPicker(prompts: availablePrompts) { prompt in
                model.setQuickBallSlot(index, promptID: prompt.id)
                pickerSlot = nil
            }
        }
    }

    private var availablePrompts: [Prompt] {
        model.store.prompts.filter { $0.deletedAt == nil }
    }

    private var rowTitle: String {
        switch state {
        case .assigned(let prompt): return prompt.title
        case .missing: return AppLocalization.string("提示词已删除")
        case .empty: return AppLocalization.string("未设置")
        }
    }

    private var rowSubtitle: String {
        switch state {
        case .assigned(let prompt):
            return prompt.body.split(separator: "\n").first.map(String.init) ?? ""
        case .missing, .empty:
            return ""
        }
    }
}

// MARK: - 提示词选择器

private struct QuickBallPromptPicker: View {
    let prompts: [Prompt]
    let onPick: (Prompt) -> Void

    @State private var query = ""

    private var filtered: [Prompt] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return prompts }
        return prompts.filter {
            $0.title.localizedCaseInsensitiveContains(keyword)
                || $0.body.localizedCaseInsensitiveContains(keyword)
                || $0.tags.localizedCaseInsensitiveContains(keyword)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("搜索提示词", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(10)
            Divider()
            if filtered.isEmpty {
                Text(LocalizedStringKey(prompts.isEmpty ? "还没有提示词" : "没有匹配的提示词"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(filtered) { prompt in
                            Button {
                                onPick(prompt)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(prompt.title)
                                        .font(.callout)
                                        .lineLimit(1)
                                    Text(LocalizedStringKey(prompt.body.split(separator: "\n").first.map(String.init) ?? "（正文为空）"))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(6)
                }
            }
        }
        .frame(width: 300, height: 340)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

// MARK: - 快捷键录制

/// 真正的按键捕获：点击按钮后让这个隐藏视图成为第一响应者，按下组合键即可。
struct QuickBallHotkeyRecorder: NSViewRepresentable {
    @Binding var recording: Bool
    var onCapture: (QuickBallHotkey) -> Void

    func makeNSView(context: Context) -> QuickBallHotkeyCaptureView {
        let view = QuickBallHotkeyCaptureView()
        view.onCapture = onCapture
        view.onCancel = { recording = false }
        return view
    }

    func updateNSView(_ view: QuickBallHotkeyCaptureView, context: Context) {
        view.onCapture = onCapture
        view.onCancel = { recording = false }
        if recording {
            view.focus()
        } else if view.window?.firstResponder === view {
            view.window?.makeFirstResponder(nil)
        }
    }
}

final class QuickBallHotkeyCaptureView: NSView {
    var onCapture: ((QuickBallHotkey) -> Void)?
    var onCancel: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    func focus() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc 取消录制
            window?.makeFirstResponder(nil)
            onCancel?()
            return
        }
        let modifiers = QuickBallModifiers(event.modifierFlags)
        guard !modifiers.isEmpty else {
            NSSound.beep()
            return
        }
        guard let key = QuickBallKeyName.display(for: event) else {
            NSSound.beep()
            return
        }
        window?.makeFirstResponder(nil)
        onCapture?(QuickBallHotkey(keyCode: event.keyCode, key: key, modifiers: modifiers))
    }

    override func resignFirstResponder() -> Bool {
        onCancel?()
        return true
    }
}

extension QuickBallModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        var value: QuickBallModifiers = []
        if flags.contains(.command) { value.insert(.command) }
        if flags.contains(.option) { value.insert(.option) }
        if flags.contains(.control) { value.insert(.control) }
        if flags.contains(.shift) { value.insert(.shift) }
        self = value
    }
}

enum QuickBallKeyName {
    /// 把按键转成简短显示文字；返回 nil 表示不接受这个键。
    static func display(for event: NSEvent) -> String? {
        switch Int(event.keyCode) {
        case 36: return "↩"
        case 48: return "⇥"
        case 49: return "Space"
        case 51: return "⌫"
        case 53: return nil
        case 115: return "↖"
        case 116: return "⇞"
        case 117: return "⌦"
        case 119: return "↘"
        case 121: return "⇟"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        default:
            let characters = (event.charactersIgnoringModifiers ?? "")
                .uppercased()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !characters.isEmpty, characters.count <= 2 else { return nil }
            return characters
        }
    }
}

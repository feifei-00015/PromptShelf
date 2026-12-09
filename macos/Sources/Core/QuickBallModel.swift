import Foundation

/// 快捷球的修饰键。Core 不依赖 AppKit，这里用独立位掩码，
/// 界面层负责与 `NSEvent.ModifierFlags`、Carbon 的热键掩码互转。
struct QuickBallModifiers: OptionSet, Hashable, Codable {
    let rawValue: UInt

    init(rawValue: UInt) {
        self.rawValue = rawValue
    }

    static let command = QuickBallModifiers(rawValue: 1 << 0)
    static let option = QuickBallModifiers(rawValue: 1 << 1)
    static let control = QuickBallModifiers(rawValue: 1 << 2)
    static let shift = QuickBallModifiers(rawValue: 1 << 3)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(UInt.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// 唤出快捷球的全局快捷键。
struct QuickBallHotkey: Codable, Equatable, Hashable {
    /// 虚拟键码（与 AppKit / Carbon 一致）。
    var keyCode: UInt16
    /// 按键的显示文字，例如 "Q"、"Space"。
    var key: String
    var modifiers: QuickBallModifiers

    static let `default` = QuickBallHotkey(keyCode: 12, key: "Q", modifiers: [.control, .option])

    var isValid: Bool {
        !key.isEmpty && !modifiers.isEmpty
    }

    /// 按 macOS 习惯排序：⌃⌥⇧⌘。
    var displayString: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + key
    }
}

/// 快捷球的全部设置。保存在数据库里，跟工作台一样走 JSON 编码。
struct QuickBallSettings: Codable, Equatable {
    /// 快捷球最多 10 个栏位。
    static let slotCount = 10

    var enabled: Bool
    var hotkey: QuickBallHotkey
    /// 每个栏位存一个提示词 ID；nil 表示空位。
    private(set) var slots: [Int?]

    init(enabled: Bool = true,
         hotkey: QuickBallHotkey = .default,
         slots: [Int?] = []) {
        self.enabled = enabled
        self.hotkey = hotkey
        self.slots = Self.normalized(slots)
    }

    private enum CodingKeys: String, CodingKey {
        case enabled
        case hotkey
        case slots
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        hotkey = try container.decodeIfPresent(QuickBallHotkey.self, forKey: .hotkey) ?? .default
        slots = Self.normalized(try container.decodeIfPresent([Int?].self, forKey: .slots) ?? [])
    }

    /// 补齐到 10 个栏位并丢掉多余的，避免旧数据长度不一致。
    static func normalized(_ slots: [Int?]) -> [Int?] {
        var result = Array(slots.prefix(slotCount))
        while result.count < slotCount { result.append(nil) }
        return result
    }

    func promptID(at index: Int) -> Int? {
        guard slots.indices.contains(index) else { return nil }
        return slots[index]
    }

    mutating func setPromptID(_ promptID: Int?, at index: Int) {
        guard slots.indices.contains(index) else { return }
        slots[index] = promptID
    }

    var assignedCount: Int {
        slots.compactMap { $0 }.count
    }
}

/// 从资源管理器拖进来的载荷（例如 `prompt:12`、`folder:3`）。
/// 资源管理器、编辑器、工作台、快捷球共用这一份解析，避免四处各写一遍。
enum DragPayload {
    static func promptID(from payload: String) -> Int? { id(from: payload, prefix: "prompt:") }
    static func folderID(from payload: String) -> Int? { id(from: payload, prefix: "folder:") }

    private static func id(from payload: String, prefix: String) -> Int? {
        guard payload.hasPrefix(prefix) else { return nil }
        return Int(payload.dropFirst(prefix.count))
    }
}

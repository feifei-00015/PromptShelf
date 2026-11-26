import Foundation

struct WorkbenchModule: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = "空模块"
    var color = "#5DADE2"
    var body = ""
    var styles: [PlaceholderStyle] = []
    var sourceID: Int?
}

/// 工作台的一行。`grouped == true` 时表示这一行是「外框组」，组内模块仍可单独编辑。
struct WorkbenchEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var grouped = false
    var modules: [WorkbenchModule]
}

/// 工作台的全部纯业务规则：新增、导入、编辑、移动、分组、拼接。
/// 不依赖 SQLite 与 SwiftUI，可直接用输入输出测试。
struct WorkbenchState: Codable, Equatable {
    var entries: [WorkbenchEntry] = []

    var modules: [WorkbenchModule] { entries.flatMap(\.modules) }

    mutating func add() {
        let colors = ["#5DADE2", "#66BB88", "#BF85D5", "#E8A23A", "#E87686"]
        entries.append(WorkbenchEntry(modules: [WorkbenchModule(color: colors[modules.count % colors.count])]))
    }

    mutating func fill(_ id: UUID, from prompt: Prompt) -> Bool {
        for i in entries.indices {
            guard let j = entries[i].modules.firstIndex(where: { $0.id == id }) else { continue }
            guard entries[i].modules[j].body.isEmpty && entries[i].modules[j].sourceID == nil else { return false }
            entries[i].modules[j].name = prompt.title
            entries[i].modules[j].body = prompt.body
            entries[i].modules[j].styles = prompt.placeholderStyles
            entries[i].modules[j].sourceID = prompt.id
            return true
        }
        return false
    }

    mutating func edit(_ id: UUID, body: String, styles: [PlaceholderStyle]) {
        for i in entries.indices {
            if let j = entries[i].modules.firstIndex(where: { $0.id == id }) {
                entries[i].modules[j].body = body
                entries[i].modules[j].styles = styles
                return
            }
        }
    }

    mutating func delete(_ id: UUID) {
        for i in entries.indices.reversed() {
            entries[i].modules.removeAll { $0.id == id }
        }
        normalize()
    }

    mutating func deleteEntry(_ id: UUID) { entries.removeAll { $0.id == id } }

    mutating func ungroup(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id && $0.grouped }) else { return }
        let singles = entries[index].modules.map { WorkbenchEntry(modules: [$0]) }
        entries.replaceSubrange(index...index, with: singles)
    }

    /// 缝隙处移动整行或单个模块；卡片处把模块并入目标所在的一层组。
    mutating func move(_ sourceID: UUID, before targetID: UUID?, groupWith memberID: UUID? = nil, after: Bool = false) -> Bool {
        guard sourceID != targetID && sourceID != memberID else { return false }
        var copy = self
        guard let sourceIndex = copy.entries.firstIndex(where: { $0.id == sourceID || $0.modules.contains { $0.id == sourceID } }) else { return false }
        let moving: WorkbenchEntry
        if copy.entries[sourceIndex].id == sourceID {
            moving = copy.entries.remove(at: sourceIndex)
        } else {
            let moduleIndex = copy.entries[sourceIndex].modules.firstIndex { $0.id == sourceID }!
            moving = WorkbenchEntry(modules: [copy.entries[sourceIndex].modules.remove(at: moduleIndex)])
            copy.normalize()
        }
        if let memberID {
            guard let index = copy.entries.firstIndex(where: { $0.modules.contains { $0.id == memberID } }),
                  let position = copy.entries[index].modules.firstIndex(where: { $0.id == memberID }),
                  !copy.entries[index].modules[position].body.isEmpty else { return false }
            copy.entries[index].modules.insert(contentsOf: moving.modules, at: position + (after ? 1 : 0))
            copy.entries[index].grouped = true
        } else {
            let index: Int
            if let targetID {
                guard let found = copy.entries.firstIndex(where: { $0.id == targetID }) else { return false }
                index = found + (after ? 1 : 0)
            } else { index = copy.entries.count }
            copy.entries.insert(moving, at: index)
        }
        self = copy
        return true
    }

    /// 按模块顺序拼接非空正文，并用 UTF-16 偏移平移占位符样式。
    func combined() -> (body: String, styles: [PlaceholderStyle]) {
        var result = ""
        var styles: [PlaceholderStyle] = []
        for module in modules where !module.body.isEmpty {
            if !result.isEmpty { result += "\n\n" }
            let offset = (result as NSString).length
            result += module.body
            styles += module.styles.map { PlaceholderStyle(location: $0.location + offset, length: $0.length, color: $0.color) }
        }
        return (result, styles)
    }

    private mutating func normalize() {
        entries.removeAll { $0.modules.isEmpty }
        for i in entries.indices where entries[i].modules.count == 1 { entries[i].grouped = false }
    }
}
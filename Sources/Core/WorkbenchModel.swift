import Foundation

/// 工作台里的一张卡片。卡片内容始终是提示词的副本，编辑不会写回来源提示词。
struct WorkbenchModule: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = "空模块"
    var color = "#5DADE2"
    var body = ""
    var styles: [PlaceholderStyle] = []
    var sourceID: Int?
    /// 卡片是完整展开还是收起。收起后只显示几行预览，方便换序和编组。
    var collapsed = false
    /// 非空表示这张卡片属于同一个编组；编组内的卡片保持连续排列。
    var groupID: UUID?

    init() {}

    init(id: UUID = UUID(), name: String = "空模块", color: String = "#5DADE2",
         body: String = "", styles: [PlaceholderStyle] = [], sourceID: Int? = nil,
         collapsed: Bool = false, groupID: UUID? = nil) {
        self.id = id
        self.name = name
        self.color = color
        self.body = body
        self.styles = styles
        self.sourceID = sourceID
        self.collapsed = collapsed
        self.groupID = groupID
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, color, body, styles, sourceID, collapsed, groupID
    }

    /// 旧数据没有 `collapsed` / `groupID`，用可选解码保证升级后还能读出来。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "空模块"
        color = try container.decodeIfPresent(String.self, forKey: .color) ?? "#5DADE2"
        body = try container.decodeIfPresent(String.self, forKey: .body) ?? ""
        styles = try container.decodeIfPresent([PlaceholderStyle].self, forKey: .styles) ?? []
        sourceID = try container.decodeIfPresent(Int.self, forKey: .sourceID)
        collapsed = try container.decodeIfPresent(Bool.self, forKey: .collapsed) ?? false
        groupID = try container.decodeIfPresent(UUID.self, forKey: .groupID)
    }
}

/// 工作台的全部纯业务规则：新增、导入、编辑、移动、编组、拼接。
/// 不依赖 SQLite 与 SwiftUI，可直接用输入输出测试。
///
/// 卡片按数组顺序从上到下排列；同一编组的卡片 `groupID` 相同且必须连续。
/// 用扁平数组而不是“行 + 组”两层结构，卡片级换序和跨组移动会简单很多。
struct WorkbenchState: Codable, Equatable {
    var cards: [WorkbenchModule] = []

    static let colors = ["#5DADE2", "#66BB88", "#BF85D5", "#E8A23A", "#E87686"]

    init() {}

    init(cards: [WorkbenchModule]) {
        self.cards = cards
        normalize()
    }

    private enum CodingKeys: String, CodingKey {
        case cards
        case entries
    }

    /// 兼容旧版本 `{ entries: [{ grouped, modules }] }` 的结构。
    private struct LegacyEntry: Codable {
        var grouped: Bool?
        var modules: [WorkbenchModule]
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let cards = try container.decodeIfPresent([WorkbenchModule].self, forKey: .cards) {
            self.cards = cards
        } else if let entries = try container.decodeIfPresent([LegacyEntry].self, forKey: .entries) {
            var migrated: [WorkbenchModule] = []
            for entry in entries {
                let groupID = (entry.grouped == true && entry.modules.count > 1) ? UUID() : nil
                for var module in entry.modules {
                    module.groupID = groupID
                    migrated.append(module)
                }
            }
            self.cards = migrated
        } else {
            self.cards = []
        }
        normalize()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(cards, forKey: .cards)
    }

    // MARK: - 查询

    var modules: [WorkbenchModule] { cards }

    var groupIDs: [UUID] {
        var seen: Set<UUID> = []
        var result: [UUID] = []
        for card in cards {
            guard let groupID = card.groupID, !seen.contains(groupID) else { continue }
            seen.insert(groupID)
            result.append(groupID)
        }
        return result
    }

    func index(of id: UUID) -> Int? {
        cards.firstIndex { $0.id == id }
    }

    func card(_ id: UUID) -> WorkbenchModule? {
        cards.first { $0.id == id }
    }

    func members(of groupID: UUID) -> [WorkbenchModule] {
        cards.filter { $0.groupID == groupID }
    }

    // MARK: - 新增与导入

    @discardableResult
    mutating func add(defaultName: String = "空模块") -> UUID {
        let module = WorkbenchModule(name: defaultName,
                                     color: Self.colors[cards.count % Self.colors.count])
        cards.append(module)
        return module.id
    }

    /// 从提示词复制出一张新卡片。`index` 为 nil 时追加到末尾。
    @discardableResult
    mutating func add(from prompt: Prompt, at index: Int? = nil) -> UUID {
        var module = WorkbenchModule(name: prompt.title,
                                     color: Self.colors[cards.count % Self.colors.count],
                                     body: prompt.body,
                                     styles: prompt.placeholderStyles,
                                     sourceID: prompt.id)
        module.groupID = nil
        insert(module, at: index ?? cards.count)
        return module.id
    }

    /// 把空模块填成提示词副本。已有内容的模块不能被覆盖。
    mutating func fill(_ id: UUID, from prompt: Prompt) -> Bool {
        guard let index = index(of: id) else { return false }
        guard cards[index].body.isEmpty && cards[index].sourceID == nil else { return false }
        cards[index].name = prompt.title
        cards[index].body = prompt.body
        cards[index].styles = prompt.placeholderStyles
        cards[index].sourceID = prompt.id
        return true
    }

    mutating func edit(_ id: UUID, body: String, styles: [PlaceholderStyle]) {
        guard let index = index(of: id) else { return }
        cards[index].body = body
        cards[index].styles = styles
    }

    @discardableResult
    mutating func duplicate(_ id: UUID, suffix: String = " 副本") -> UUID? {
        guard let index = index(of: id) else { return nil }
        var copy = cards[index]
        copy.id = UUID()
        copy.name = copy.name + suffix
        copy.collapsed = false
        insert(copy, at: index + 1)
        return copy.id
    }

    mutating func toggleCollapse(_ id: UUID) {
        guard let index = index(of: id) else { return }
        cards[index].collapsed.toggle()
    }

    mutating func setCollapsed(_ collapsed: Bool) {
        for index in cards.indices { cards[index].collapsed = collapsed }
    }

    // MARK: - 删除与编组

    mutating func delete(_ id: UUID) {
        cards.removeAll { $0.id == id }
        normalize()
    }

    mutating func deleteGroup(_ groupID: UUID) {
        cards.removeAll { $0.groupID == groupID }
        normalize()
    }

    mutating func ungroup(_ groupID: UUID) {
        for index in cards.indices where cards[index].groupID == groupID {
            cards[index].groupID = nil
        }
        normalize()
    }

    mutating func ungroupCard(_ id: UUID) {
        guard let index = index(of: id) else { return }
        cards[index].groupID = nil
        normalize()
    }

    /// 把选中的卡片按当前视觉顺序收进一个新编组，放在第一张选中卡片的位置。
    @discardableResult
    mutating func groupCards(_ ids: [UUID]) -> UUID? {
        let selected = Set(ids)
        let ordered = cards.filter { selected.contains($0.id) }
        guard ordered.count >= 2, let anchor = ordered.first else { return nil }

        let groupID = UUID()
        var result: [WorkbenchModule] = []
        var placed = false
        for card in cards {
            if selected.contains(card.id) {
                if !placed && card.id == anchor.id {
                    for var member in ordered {
                        member.groupID = groupID
                        result.append(member)
                    }
                    placed = true
                }
                continue
            }
            result.append(card)
        }
        cards = result
        normalize()
        return groupID
    }

    /// 把一张卡片并入另一张卡片所在的编组；目标未编组时新建一个两卡片编组。
    @discardableResult
    mutating func group(_ id: UUID, with targetID: UUID, after: Bool) -> Bool {
        guard id != targetID,
              let sourceIndex = index(of: id),
              index(of: targetID) != nil else { return false }

        var moving = cards.remove(at: sourceIndex)
        guard let targetIndex = index(of: targetID) else {
            cards.insert(moving, at: min(sourceIndex, cards.count))
            return false
        }
        let groupID = cards[targetIndex].groupID ?? UUID()
        cards[targetIndex].groupID = groupID
        moving.groupID = groupID
        let insertIndex = after ? targetIndex + 1 : targetIndex
        cards.insert(moving, at: min(insertIndex, cards.count))
        normalize()
        return true
    }

    // MARK: - 排序

    /// 把卡片移动到目标卡片前面或后面。落在编组内部时会自动并进该编组，
    /// 移出编组时则变回独立卡片，保证同组卡片始终连续。
    @discardableResult
    mutating func move(_ id: UUID, relativeTo targetID: UUID, after: Bool,
                       leavingGroup: Bool = false) -> Bool {
        guard id != targetID,
              let sourceIndex = index(of: id),
              index(of: targetID) != nil else { return false }

        var moving = cards.remove(at: sourceIndex)
        guard let targetIndex = index(of: targetID) else {
            cards.insert(moving, at: min(sourceIndex, cards.count))
            return false
        }

        let insertIndex = after ? targetIndex + 1 : targetIndex
        let prevGroup = insertIndex > 0 ? cards[insertIndex - 1].groupID : nil
        let nextGroup = insertIndex < cards.count ? cards[insertIndex].groupID : nil

        if let prevGroup, prevGroup == nextGroup {
            // 落点在同组两张卡片之间：并入该编组。
            moving.groupID = prevGroup
        } else if leavingGroup {
            // 拖到编组框外面：主动退出编组。normalize 会在只剩一张时拆掉组。
            moving.groupID = nil
        } else if let groupID = moving.groupID, groupID == prevGroup || groupID == nextGroup {
            // 在自己编组的首尾移动：保留编组。
        } else {
            moving.groupID = nil
        }

        cards.insert(moving, at: min(insertIndex, cards.count))
        normalize()
        return true
    }

    /// 把整个编组作为一张“大卡片”移动到目标卡片或目标编组的前后。
    /// 目标本身在编组里时，按整个目标编组的首尾插入，避免把组拆开。
    @discardableResult
    mutating func moveGroup(_ groupID: UUID, relativeTo targetID: UUID, after: Bool) -> Bool {
        let members = cards.filter { $0.groupID == groupID }
        guard !members.isEmpty,
              let target = cards.first(where: { $0.id == targetID }),
              target.groupID != groupID else { return false }

        var remaining = cards.filter { $0.groupID != groupID }
        let anchorID: UUID
        if let targetGroup = target.groupID {
            let targetMembers = remaining.filter { $0.groupID == targetGroup }
            guard let first = targetMembers.first, let last = targetMembers.last else { return false }
            anchorID = after ? last.id : first.id
        } else {
            anchorID = targetID
        }
        guard let anchorIndex = remaining.firstIndex(where: { $0.id == anchorID }) else { return false }
        let insertion = min(remaining.count, after ? anchorIndex + 1 : anchorIndex)
        remaining.insert(contentsOf: members, at: insertion)
        cards = remaining
        normalize()
        return true
    }

    /// 在指定位置插入卡片；落点位于编组内部时自动并入该编组。
    mutating func insert(_ module: WorkbenchModule, at index: Int) {
        var card = module
        let position = min(max(0, index), cards.count)
        let prevGroup = position > 0 ? cards[position - 1].groupID : nil
        let nextGroup = position < cards.count ? cards[position].groupID : nil
        if let prevGroup, prevGroup == nextGroup {
            card.groupID = prevGroup
        } else {
            card.groupID = nil
        }
        cards.insert(card, at: position)
        normalize()
    }

    // MARK: - 拼接

    /// 按卡片顺序拼接非空正文，并用 UTF-16 偏移平移占位符样式。
    func combined() -> (body: String, styles: [PlaceholderStyle]) {
        var result = ""
        var styles: [PlaceholderStyle] = []
        for module in cards where !module.body.isEmpty {
            if !result.isEmpty { result += "\n\n" }
            let offset = (result as NSString).length
            result += module.body
            styles += module.styles.map {
                PlaceholderStyle(location: $0.location + offset, length: $0.length, color: $0.color)
            }
        }
        return (result, styles)
    }

    // MARK: - 规范化

    /// 清理只剩一张卡片的编组，并把不连续出现的组 ID 拆开，避免渲染出两个同名编组。
    private mutating func normalize() {
        // 两个清理步骤会互相影响：拆开不连续的组之后，某组可能只剩一张卡片。
        // 必须反复跑到没有变化，否则会留下「单卡编组」。
        var changed = true
        while changed {
            changed = false

            var counts: [UUID: Int] = [:]
            for card in cards {
                if let groupID = card.groupID { counts[groupID, default: 0] += 1 }
            }
            for index in cards.indices {
                if let groupID = cards[index].groupID, (counts[groupID] ?? 0) < 2 {
                    cards[index].groupID = nil
                    changed = true
                }
            }

            // 同一编组的卡片必须连续。出现被拆开的情况时，把成员整体收拢到
            // 第一次出现的位置，而不是把后一段的成员踢出编组——后者会静默丢分组。
            var members: [UUID: [WorkbenchModule]] = [:]
            for card in cards {
                if let groupID = card.groupID { members[groupID, default: []].append(card) }
            }
            var compacted = false
            for (groupID, list) in members where list.count > 1 {
                let positions = cards.indices.filter { cards[$0].groupID == groupID }
                guard let first = positions.first, let last = positions.last else { continue }
                guard last - first + 1 != positions.count else { continue }
                var rebuilt: [WorkbenchModule] = []
                var placed: Set<UUID> = []
                for card in cards {
                    guard let cardGroup = card.groupID else {
                        rebuilt.append(card)
                        continue
                    }
                    guard !placed.contains(cardGroup) else { continue }
                    placed.insert(cardGroup)
                    rebuilt.append(contentsOf: members[cardGroup] ?? [card])
                }
                cards = rebuilt
                compacted = true
                break
            }
            if compacted { changed = true }
        }
    }
}
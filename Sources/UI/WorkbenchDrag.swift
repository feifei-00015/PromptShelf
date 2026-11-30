import SwiftUI

enum WorkbenchCoordinateSpace {
    static let name = "PromptShelf.workbench.content"
}

struct WorkbenchCardFrameKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

struct WorkbenchGroupFrameKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

enum WorkbenchDragSource: Equatable {
    case card(UUID)
    case group(UUID)
}

enum WorkbenchDropTarget: Equatable {
    /// 插到某张卡片前面或后面。
    case insert(cardID: UUID, after: Bool)
    /// 停在卡片中间满 1 秒后，松手把两张卡片编成一组。
    case group(cardID: UUID, after: Bool)
}

/// 工作台卡片/编组的自绘拖拽。用 DragGesture + 卡片 frame 自己算落点，
/// 不依赖系统拖放对“缝隙”的识别，所以卡片之间、组之间都能稳定换序。
final class WorkbenchDragController: ObservableObject {
    @Published private(set) var source: WorkbenchDragSource?
    @Published private(set) var location: CGPoint = .zero
    @Published private(set) var target: WorkbenchDropTarget?
    /// 在目标卡片中间停留满 1 秒后变 true，界面这时才出现编组方框。
    @Published private(set) var groupArmed = false
    /// 卡片被拖出自己所在的编组框，松手后会退出编组。
    @Published private(set) var leavingGroup = false

    var frames: [UUID: CGRect] = [:]
    var groupFrames: [UUID: CGRect] = [:]
    private var groupTargetID: UUID?
    private var groupTask: Task<Void, Never>?
    private weak var model: LibraryViewModel?

    func begin(_ source: WorkbenchDragSource, at point: CGPoint, model: LibraryViewModel) {
        cancelGroupTimer()
        self.model = model
        self.source = source
        location = point
        target = nil
        groupArmed = false
        groupTargetID = nil
        update(at: point)
    }

    func update(at point: CGPoint) {
        guard let source else { return }
        location = point
        let next = computeTarget(at: point)
        leavingGroup = shouldLeaveGroup(at: point, source: source) && next != nil
        if case .group(let cardID, _)? = next {
            if groupTargetID != cardID { startGroupTimer(for: cardID) }
        } else {
            cancelGroupTimer()
        }
        target = next
    }

    func end() {
        guard let source, let target, let model else {
            reset()
            return
        }
        switch (source, target) {
        case (.card(let id), .group(let targetID, let after)):
            if groupArmed {
                model.groupWorkbenchCard(id, with: targetID, after: after)
            } else {
                model.moveWorkbenchCard(id, relativeTo: targetID, after: after,
                                        leavingGroup: leavingGroup)
            }
        case (.card(let id), .insert(let targetID, let after)):
            model.moveWorkbenchCard(id, relativeTo: targetID, after: after,
                                    leavingGroup: leavingGroup)
        case (.group(let groupID), .insert(let targetID, let after)):
            model.moveWorkbenchGroup(groupID, relativeTo: targetID, after: after)
        default:
            break
        }
        reset()
    }

    func reset() {
        cancelGroupTimer()
        source = nil
        target = nil
        location = .zero
        groupArmed = false
        leavingGroup = false
    }

    // MARK: - 落点

    private func computeTarget(at point: CGPoint) -> WorkbenchDropTarget? {
        guard let source, let model else { return nil }
        let cards = model.workbench.cards
        guard !cards.isEmpty, !frames.isEmpty else { return nil }

        let sourceIDs: Set<UUID>
        switch source {
        case .card(let id):
            sourceIDs = [id]
        case .group(let groupID):
            sourceIDs = Set(cards.filter { $0.groupID == groupID }.map(\.id))
        }
        let eligible = cards.filter { !sourceIDs.contains($0.id) }
        guard !eligible.isEmpty else { return nil }

        let bounds = frames.values.reduce(CGRect.null) { $0.union($1) }
        guard bounds.insetBy(dx: -80, dy: -120).contains(point) else { return nil }

        switch source {
        case .card:
            return cardTarget(at: point, eligible: eligible, model: model, sourceID: sourceIDs.first)
        case .group:
            return groupTarget(at: point, eligible: eligible)
        }
    }

    private func cardTarget(at point: CGPoint, eligible: [WorkbenchModule],
                            model: LibraryViewModel, sourceID: UUID?) -> WorkbenchDropTarget? {
        if let card = eligible.first(where: { frames[$0.id]?.contains(point) == true }),
           let frame = frames[card.id] {
            let ratio = (point.y - frame.minY) / max(frame.height, 1)
            let after = point.y > frame.midY
            if ratio > 0.30 && ratio < 0.70 {
                let sourceGroup = sourceID.flatMap { id in
                    model.workbench.cards.first { $0.id == id }?.groupID
                }
                if let sourceGroup, sourceGroup == card.groupID, card.groupID != nil {
                    return .insert(cardID: card.id, after: after)
                }
                return .group(cardID: card.id, after: after)
            }
            return .insert(cardID: card.id, after: ratio >= 0.70)
        }
        return gapTarget(at: point, eligible: eligible)
    }

    /// 整组拖动时把目标编组当成一张大卡片，只按整个组的首尾插入。
    private func groupTarget(at point: CGPoint, eligible: [WorkbenchModule]) -> WorkbenchDropTarget? {
        let units = makeUnits(from: eligible)
        guard !units.isEmpty else { return nil }
        let containing = units.first { $0.minY <= point.y && point.y <= $0.maxY }
        let unit: UnitTarget?
        if let containing {
            unit = containing
        } else {
            unit = units.min { distance(from: point.y, to: $0) < distance(from: point.y, to: $1) }
        }
        guard let unit else { return nil }
        let after = point.y > (unit.minY + unit.maxY) / 2
        return .insert(cardID: after ? unit.lastID : unit.firstID, after: after)
    }

    private func gapTarget(at point: CGPoint, eligible: [WorkbenchModule]) -> WorkbenchDropTarget? {
        let sorted = eligible.compactMap { card -> (WorkbenchModule, CGRect)? in
            guard let frame = frames[card.id] else { return nil }
            return (card, frame)
        }.sorted { $0.1.minY < $1.1.minY }
        guard !sorted.isEmpty else { return nil }
        for (card, frame) in sorted where point.y < frame.midY {
            return .insert(cardID: card.id, after: false)
        }
        guard let last = sorted.last else { return nil }
        return .insert(cardID: last.0.id, after: true)
    }

    private struct UnitTarget {
        let firstID: UUID
        let lastID: UUID
        let minY: CGFloat
        let maxY: CGFloat
    }

    private func makeUnits(from cards: [WorkbenchModule]) -> [UnitTarget] {
        var result: [UnitTarget] = []
        var index = 0
        while index < cards.count {
            let card = cards[index]
            var members = [card]
            if let groupID = card.groupID {
                var next = index + 1
                while next < cards.count, cards[next].groupID == groupID {
                    members.append(cards[next])
                    next += 1
                }
                index = next
            } else {
                index += 1
            }
            let memberFrames = members.compactMap { frames[$0.id] }
            guard let firstFrame = memberFrames.min(by: { $0.minY < $1.minY }),
                  let lastFrame = memberFrames.max(by: { $0.maxY < $1.maxY }),
                  let firstID = members.first?.id,
                  let lastID = members.last?.id else { continue }
            result.append(UnitTarget(firstID: firstID, lastID: lastID,
                                     minY: firstFrame.minY, maxY: lastFrame.maxY))
        }
        return result
    }

    private func distance(from y: CGFloat, to unit: UnitTarget) -> CGFloat {
        if y < unit.minY { return unit.minY - y }
        if y > unit.maxY { return y - unit.maxY }
        return 0
    }

    private func shouldLeaveGroup(at point: CGPoint, source: WorkbenchDragSource) -> Bool {
        guard case .card(let id) = source, let model,
              let card = model.workbench.cards.first(where: { $0.id == id }),
              let groupID = card.groupID,
              let frame = groupFrames[groupID] else { return false }
        return !frame.contains(point)
    }

    // MARK: - 1 秒编组

    private func startGroupTimer(for cardID: UUID) {
        groupTask?.cancel()
        groupTask = nil
        groupTargetID = cardID
        groupArmed = false
        groupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1000))
            guard !Task.isCancelled, let self else { return }
            self.groupArmed = true
            self.groupTask = nil
        }
    }

    private func cancelGroupTimer() {
        guard groupTask != nil || groupArmed || groupTargetID != nil else { return }
        groupTask?.cancel()
        groupTask = nil
        groupTargetID = nil
        groupArmed = false
    }
}

// MARK: - 拖动时的浮层

struct WorkbenchDragOverlay: View {
    @ObservedObject var drag: WorkbenchDragController
    @ObservedObject var model: LibraryViewModel
    @Environment(\.appAccent) private var accent

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                if let target = drag.target {
                    targetIndicator(target)
                }
                if drag.leavingGroup, drag.location != .zero {
                    Label("松手移出编组", systemImage: "rectangle.badge.minus")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.orange, in: Capsule())
                        .position(x: min(max(drag.location.x, 76), max(76, geometry.size.width - 76)),
                                  y: drag.location.y + 26)
                }
                if let source = drag.source, drag.location != .zero {
                    sourcePreview(source)
                        .position(x: min(max(drag.location.x, 72), max(72, geometry.size.width - 72)),
                                  y: max(drag.location.y - 24, 24))
                }
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func targetIndicator(_ target: WorkbenchDropTarget) -> some View {
        switch target {
        case .insert(let cardID, let after):
            if let frame = drag.frames[cardID],
               let y = insertionY(cardID: cardID, after: after) {
                Capsule()
                    .fill(accent)
                    .frame(width: frame.width, height: 3)
                    .position(x: frame.midX, y: y)
            }

        case .group(let cardID, let after):
            if let frame = drag.frames[cardID] {
                if drag.groupArmed {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(accent.opacity(0.07))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(accent, lineWidth: 2)
                        }
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)

                    Text("松手编组")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(accent, in: Capsule())
                        .position(x: frame.minX + 46, y: max(frame.minY - 10, 10))

                    if case .card(let sourceID)? = drag.source,
                       let sourceFrame = drag.frames[sourceID] {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(accent.opacity(0.65),
                                          style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                            .frame(width: sourceFrame.width, height: sourceFrame.height)
                            .position(x: sourceFrame.midX, y: sourceFrame.midY)
                    }
                } else {
                    // 还没满 1 秒：只给一条淡淡的插入线，不显示进度。
                    Capsule()
                        .fill(accent.opacity(0.35))
                        .frame(width: frame.width, height: 2)
                        .position(x: frame.midX, y: after ? frame.maxY + 3 : frame.minY - 3)
                }
            }
        }
    }

    /// 整组拖动时把插入线画在编组容器的外侧，而不是第一张卡片的内侧。
    private func insertionY(cardID: UUID, after: Bool) -> CGFloat? {
        guard let frame = drag.frames[cardID] else { return nil }
        if case .group = drag.source,
           let card = model.workbench.cards.first(where: { $0.id == cardID }),
           let groupID = card.groupID {
            let groupFrames = model.workbench.cards
                .filter { $0.groupID == groupID }
                .compactMap { drag.frames[$0.id] }
            if let minY = groupFrames.map(\.minY).min(), let maxY = groupFrames.map(\.maxY).max() {
                return after ? maxY + 10 : minY - 32
            }
        }
        return after ? frame.maxY + 3 : frame.minY - 3
    }

    private func sourcePreview(_ source: WorkbenchDragSource) -> some View {
        let title: String
        let color: String
        switch source {
        case .card(let id):
            let card = model.workbench.cards.first { $0.id == id }
            title = card?.name ?? AppLocalization.string("模块")
            color = card?.color ?? "#5DADE2"
        case .group(let groupID):
            let members = model.workbench.cards.filter { $0.groupID == groupID }
            title = "编组 · \(members.count) 张"
            color = members.first?.color ?? "#5DADE2"
        }
        return HStack(spacing: 6) {
            Circle().fill(Color(hex: color)).frame(width: 8, height: 8)
            Text(title).font(.caption).lineLimit(1)
            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }
}
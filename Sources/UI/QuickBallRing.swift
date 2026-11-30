import AppKit
import SwiftUI

/// 快捷球当前的选中栏位（在 items 里的下标）。AppKit 命中层写入，SwiftUI 只负责画。
final class QuickBallSelection: ObservableObject {
    @Published var index: Int?
}

/// 环上的一张卡：一个已设置且仍然存在的提示词。
struct QuickBallRingItem: Identifiable, Equatable {
    /// 设置页里的栏位序号（0 起）。卡片上的数字和数字键都用它 +1。
    let slot: Int
    let promptID: Int
    let title: String
    let body: String

    var id: Int { slot }
    var displayNumber: Int { slot + 1 }
}

/// 扇形环的几何与命中规则。抽成纯计算，测试里可以直接验证。
enum QuickBallRingLayout {
    static let cardSize = CGSize(width: 128, height: 112)
    static let baseRadius: CGFloat = 170

    /// 一整圈均分：10 张卡正好围成闭合的圆环。
    static func anglePerCard(count: Int) -> Double {
        guard count > 0 else { return 0 }
        return 360 / Double(count)
    }

    /// 卡片张得越密，半径越大，保证相邻卡片只是轻轻相切、不会叠成一团。
    /// 卡片尺寸保持不变；只有 8 张以上才会把环撑大。
    static func radius(count: Int) -> CGFloat {
        guard count > 2 else { return baseRadius }
        let ideal = (cardSize.width / 2 + 3) / CGFloat(sin(.pi / Double(count)))
        return max(baseRadius, ideal)
    }

    /// 0 度在正上方，顺时针增大。
    static func angle(index: Int, count: Int) -> Double {
        Double(index) * anglePerCard(count: count)
    }

    static func windowSize(count: Int) -> CGFloat {
        max(360, (radius(count: count) + cardSize.height) * 2 + 40)
    }

    static func center(in size: CGSize) -> CGPoint {
        CGPoint(x: size.width / 2, y: size.height / 2)
    }

    /// 卡片中心（坐标系与 SwiftUI 一致：左上角原点，y 向下）。
    static func cardCenter(index: Int, count: Int, in size: CGSize) -> CGPoint {
        let radians = angle(index: index, count: count) * .pi / 180
        let center = center(in: size)
        return CGPoint(x: center.x + CGFloat(sin(radians)) * radius(count: count),
                       y: center.y - CGFloat(cos(radians)) * radius(count: count))
    }

    /// 命中哪张卡。重叠时按绘制层级：选中卡最上，其余前面的盖住后面的。
    static func hitTest(point: CGPoint, count: Int, in size: CGSize, selected: Int?) -> Int? {
        guard count > 0 else { return nil }
        var order: [Int] = []
        if let selected, (0..<count).contains(selected) { order.append(selected) }
        order.append(contentsOf: (0..<count).filter { $0 != selected })

        let hitSize = CGSize(width: cardSize.width + 8, height: cardSize.height + 8)
        for index in order {
            let center = cardCenter(index: index, count: count, in: size)
            let rect = CGRect(x: center.x - hitSize.width / 2,
                              y: center.y - hitSize.height / 2,
                              width: hitSize.width,
                              height: hitSize.height)
            if rect.contains(point) { return index }
        }
        return nil
    }

    /// 只把「已设置、提示词还在」的栏位放上环；没有栏位时环为空。
    static func items(settings: QuickBallSettings, prompts: [Prompt]) -> [QuickBallRingItem] {
        settings.slots.enumerated().compactMap { slot, promptID in
            guard let promptID,
                  let prompt = prompts.first(where: { $0.id == promptID && $0.deletedAt == nil })
            else { return nil }
            return QuickBallRingItem(slot: slot,
                                     promptID: prompt.id,
                                     title: prompt.title,
                                     body: prompt.body)
        }
    }
}

// MARK: - 卡片形状

/// 扇形卡片：顶边宽、底边向圆心收窄，四角带圆角。
/// 几何参考 yuzeguitarist/Orbit（MIT License）的 ArcTrapezoidShape，做了简化。
struct QuickBallCardShape: Shape {
    var slantDegrees: Double = 10
    var cornerRadius: CGFloat = 14

    func path(in rect: CGRect) -> Path {
        let inset = rect.height * CGFloat(tan(slantDegrees * .pi / 180))
        let points = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX - inset, y: rect.maxY),
            CGPoint(x: rect.minX + inset, y: rect.maxY)
        ]
        return Path(roundedPolygon: points, radius: cornerRadius)
    }
}

private extension Path {
    init(roundedPolygon points: [CGPoint], radius: CGFloat) {
        self.init()
        guard points.count > 2 else { return }
        let r = max(0, radius)
        for index in points.indices {
            let previous = points[(index + points.count - 1) % points.count]
            let current = points[index]
            let next = points[(index + 1) % points.count]
            let toPrevious = Path.unitVector(from: current, to: previous)
            let toNext = Path.unitVector(from: current, to: next)
            let start = CGPoint(x: current.x + toPrevious.x * r, y: current.y + toPrevious.y * r)
            let end = CGPoint(x: current.x + toNext.x * r, y: current.y + toNext.y * r)
            if index == 0 {
                move(to: start)
            } else {
                addLine(to: start)
            }
            addQuadCurve(to: end, control: current)
        }
        closeSubpath()
    }

    private static func unitVector(from: CGPoint, to: CGPoint) -> CGPoint {
        let dx = to.x - from.x
        let dy = to.y - from.y
        let length = max(0.0001, sqrt(dx * dx + dy * dy))
        return CGPoint(x: dx / length, y: dy / length)
    }
}

// MARK: - 扇形环

/// 参考 Orbit 的 C 形卡片环：从上方向右展开，卡片沿圆弧旋转排布，
/// 打开时逐张弹出；悬停或Tab / ⇧Tab 切换选中，中心胶囊显示完整的提示词标题。
struct QuickBallRingView: View {
    @ObservedObject var selection: QuickBallSelection
    let items: [QuickBallRingItem]
    let size: CGSize

    @State private var progress: [Double] = []

    var body: some View {
        ZStack {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                card(index: index, item: item)
            }
            centerPill
        }
        .frame(width: size.width, height: size.height)
        .onAppear(perform: animateIn)
    }

    private func card(index: Int, item: QuickBallRingItem) -> some View {
        let cardProgress = index < progress.count ? progress[index] : 1
        let selected = selection.index == index
        let angle = QuickBallRingLayout.angle(index: index, count: items.count) * cardProgress
        let radius = QuickBallRingLayout.radius(count: items.count)
        return QuickBallRingCardView(item: item,
                                     selected: selected,
                                     angle: angle,
                                     progress: cardProgress)
            .offset(y: -radius)
            .rotationEffect(.degrees(angle))
            .zIndex(selected ? 1000 : Double(items.count - index))
    }

    private var centerPill: some View {
        let selectedItem = selection.index.flatMap { items.indices.contains($0) ? items[$0] : nil }
        return VStack(spacing: 2) {
            if let item = selectedItem {
                Text(item.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text("点击复制 · \(item.displayNumber) 号")
                    .font(.system(size: 9))
                    .foregroundStyle(Color.black.opacity(0.38))
            } else {
                Text("还没有快捷栏位")
                    .font(.system(size: 12.5, weight: .medium))
                Text("点击这里去设置")
                    .font(.system(size: 9))
                    .foregroundStyle(Color.black.opacity(0.38))
            }
        }
        .foregroundStyle(Color.black.opacity(0.62))
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .frame(maxWidth: 140)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.white.opacity(0.94))
                .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
        )
        .animation(.easeOut(duration: 0.1), value: selection.index)
        .allowsHitTesting(false)
    }

    private func animateIn() {
        guard progress.count != items.count else { return }
        progress = Array(repeating: 0, count: items.count)
        for index in items.indices {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02 + Double(index) * 0.03) {
                guard index < progress.count else { return }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                    progress[index] = 1
                }
            }
        }
    }
}

/// 环上的一张卡：白底扇形，中间是带颜色和首两个字的「图标」，下方是栏位号。
/// 卡片整体跟着圆弧旋转，图标和文字反向旋转保持正立。
struct QuickBallRingCardView: View {
    let item: QuickBallRingItem
    let selected: Bool
    let angle: Double
    let progress: Double

    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }
    private var fill: Color { isDark ? Color(white: 0.20) : .white }
    private var borderColor: Color {
        if isDark { return Color(white: selected ? 0.88 : 0.34) }
        return Color(white: selected ? 0.45 : 0.82)
    }
    private var shadowColor: Color {
        isDark ? .black.opacity(selected ? 0.5 : 0.35) : .black.opacity(selected ? 0.26 : 0.15)
    }
    private var accent: Color { quickBallAccent(item.slot) }

    private var glyph: String {
        let trimmed = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(2)).uppercased()
    }

    /// 卡片还在堆叠时只显示选中的那张，展开过程中再淡入。
    private var visibility: Double {
        if progress <= 0.001 { return selected ? 1 : 0 }
        if selected { return 1 }
        let t = (progress - 0.02) / 0.12
        return min(1, max(0, t))
    }

    var body: some View {
        let shape = QuickBallCardShape()
        ZStack {
            shape.fill(fill)
            shape.stroke(borderColor, lineWidth: selected ? 2 : 0.8)
            VStack(spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(LinearGradient(colors: [accent, accent.opacity(0.66)],
                                             startPoint: .topLeading,
                                             endPoint: .bottomTrailing))
                    Text(glyph)
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(quickBallContrast(item.slot))
                }
                .frame(width: 58, height: 58)
                Text("\(item.displayNumber)")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(isDark ? Color.white.opacity(0.45) : Color.black.opacity(0.32))
            }
            .rotationEffect(.degrees(-angle))
        }
        .frame(width: QuickBallRingLayout.cardSize.width,
               height: QuickBallRingLayout.cardSize.height)
        .shadow(color: shadowColor, radius: selected ? 14 : 8, y: selected ? 6 : 4)
        .scaleEffect(selected ? 1.1 : 1)
        .opacity(visibility)
        .animation(.spring(response: 0.18, dampingFraction: 0.8), value: selected)
        .allowsHitTesting(false)
    }
}
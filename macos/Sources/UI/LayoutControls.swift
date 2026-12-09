import AppKit
import SwiftUI

/// 可拖拽的分栏边界。direction 为 +1 表示向右拖动变宽，-1 表示向左拖动变宽。
struct ResizeHandle: View {
    @Binding var width: CGFloat
    let range: ClosedRange<CGFloat>
    let direction: CGFloat
    @State private var startWidth: CGFloat?
    @State private var hovering = false
    @State private var cursorPushed = false

    var body: some View {
        ZStack(alignment: direction > 0 ? .trailing : .leading) {
            Color.clear
            Rectangle()
                .fill(Color.black.opacity(hovering ? 1 : 0.75))
                .frame(width: 1)
        }
        .frame(width: 6)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            if inside && !cursorPushed {
                NSCursor.resizeLeftRight.push()
                cursorPushed = true
            } else if !inside && cursorPushed {
                NSCursor.pop()
                cursorPushed = false
            }
        }
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                if startWidth == nil { startWidth = width }
                let base = startWidth ?? width
                width = min(range.upperBound, max(range.lowerBound, base + direction * value.translation.width))
            }
            .onEnded { _ in startWidth = nil })
        .accessibilityLabel("调整区域宽度")
    }
}

/// 垂直方向的分栏边界：向上拖动增加高度。
struct VerticalResizeHandle: View {
    @Binding var height: CGFloat
    let range: ClosedRange<CGFloat>
    @State private var startHeight: CGFloat?
    @State private var hovering = false
    @State private var cursorPushed = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear
            Rectangle()
                .fill(Color.black.opacity(hovering ? 1 : 0.75))
                .frame(height: 1)
        }
        .frame(height: 6)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            if inside && !cursorPushed {
                NSCursor.resizeUpDown.push()
                cursorPushed = true
            } else if !inside && cursorPushed {
                NSCursor.pop()
                cursorPushed = false
            }
        }
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                if startHeight == nil { startHeight = height }
                let base = startHeight ?? height
                height = min(range.upperBound, max(range.lowerBound, base - value.translation.height))
            }
            .onEnded { _ in startHeight = nil })
        .accessibilityLabel("调整标签面板高度")
    }
}

/// 标签胶囊的自动换行布局。
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return CGSize(width: width == .infinity ? x : width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// 左栏底部区域的尺寸约束，保证垃圾桶展开时仍给树留出空间。
enum ExplorerLayout {
    static let topChromeHeight: CGFloat = 96
    static let trashRowHeight: CGFloat = 28
    static let tagHandleHeight: CGFloat = 5
    static let minTreeHeight: CGFloat = 150
    static let maxTrashListHeight: CGFloat = 180
    static let minTrashListHeight: CGFloat = 60

    static func tagPanelHeight(stored: CGFloat, paneHeight: CGFloat) -> CGFloat {
        let maximum = max(90, paneHeight - topChromeHeight - minTreeHeight - trashRowHeight - minTrashListHeight)
        return min(max(90, stored), maximum)
    }

    static func trashListHeight(itemCount: Int, paneHeight: CGFloat, tagHeight: CGFloat) -> CGFloat {
        let desired = CGFloat(max(itemCount, 1)) * 25 + 12
        let maximum = max(minTrashListHeight,
                          paneHeight - topChromeHeight - minTreeHeight - trashRowHeight
                          - tagHeight - (tagHeight > 0 ? tagHandleHeight : 0))
        return max(44, min(desired, min(maxTrashListHeight, maximum)))
    }

    /// 底部区域占满时，提示词树实际还能拿到的高度。测试用它校验垃圾桶不遮挡提示词。
    static func treeHeight(paneHeight: CGFloat, tagHeight: CGFloat, trashHeight: CGFloat) -> CGFloat {
        max(0, paneHeight - topChromeHeight - tagHeight - trashHeight - trashRowHeight
            - (tagHeight > 0 ? tagHandleHeight : 0) - 3)
    }
}

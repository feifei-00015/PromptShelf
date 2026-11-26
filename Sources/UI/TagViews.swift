import SwiftUI

/// 标签胶囊：矩形主体 + 右侧尖角。
struct TagBadgeShape: Shape {
    var pointLength: CGFloat = 7
    var cornerRadius: CGFloat = 4

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let bodyRight = rect.maxX - pointLength
        path.move(to: CGPoint(x: rect.minX + cornerRadius, y: rect.minY))
        path.addLine(to: CGPoint(x: bodyRight, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: bodyRight, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + cornerRadius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - cornerRadius),
                          control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + cornerRadius))
        path.addQuadCurve(to: CGPoint(x: rect.minX + cornerRadius, y: rect.minY),
                          control: CGPoint(x: rect.minX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

/// 可移除的标签胶囊，颜色由标签名自动分配。
struct EditableTagBadge: View {
    let tag: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(tag).font(.caption)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .frame(width: 13, height: 13)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("移除标签")
        }
        .foregroundStyle(contrastColor(for: TagStyle.hex(for: tag)))
        .padding(.leading, 8)
        .padding(.trailing, 14)
        .padding(.vertical, 4)
        .background(TagStyle.color(for: tag), in: TagBadgeShape())
    }
}

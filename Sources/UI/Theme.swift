import AppKit
import SwiftUI

func color(hex: String) -> Color {
    let value = Int(hex.dropFirst(), radix: 16) ?? 0xE8A23A
    return Color(red: Double((value >> 16) & 255) / 255,
                 green: Double((value >> 8) & 255) / 255,
                 blue: Double(value & 255) / 255)
}

func colorHex(_ color: Color) -> String {
    let value = NSColor(color).usingColorSpace(.deviceRGB) ?? .orange
    return String(format: "#%02X%02X%02X", Int(value.redComponent * 255),
                  Int(value.greenComponent * 255), Int(value.blueComponent * 255))
}

func workbenchColor(_ hex: String) -> Color {
    let n = Int(hex.dropFirst(), radix: 16) ?? 0x5DADE2
    return Color(red: Double((n >> 16) & 255) / 255, green: Double((n >> 8) & 255) / 255, blue: Double(n & 255) / 255)
}

/// 标签颜色的确定性映射：同一个标签名始终得到同一种颜色，不需要额外存储。
enum TagStyle {
    static let palette = ["#5DADE2", "#66BB88", "#BF85D5", "#E8A23A", "#E87686", "#4DB6AC", "#9575CD", "#FFB74D"]

    static func color(for tag: String) -> Color {
        let value = Int(hex(for: tag).dropFirst(), radix: 16) ?? 0
        return Color(red: Double((value >> 16) & 255) / 255,
                     green: Double((value >> 8) & 255) / 255,
                     blue: Double(value & 255) / 255)
    }

    static func hex(for tag: String) -> String {
        var hash: UInt64 = 1469598103934665603
        for scalar in tag.unicodeScalars {
            hash = (hash ^ UInt64(scalar.value)) &* 1099511628211
        }
        return palette[Int(hash % UInt64(palette.count))]
    }
}

/// 资源管理器顶部统一尺寸的图标按钮。
struct ExplorerIconButtonStyle: ButtonStyle {
    var active = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body)
            .foregroundStyle(active ? Color.accentColor : Color.primary)
            .background(active ? Color.accentColor.opacity(0.18)
                        : configuration.isPressed ? Color.primary.opacity(0.14)
                        : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 5))
    }
}

/// 根据底色亮度选择黑/白文字，保证标签与色块上的数字可读。
func contrastColor(for hex: String) -> Color {
    let value = Int(hex.dropFirst(), radix: 16) ?? 0
    let r = Double((value >> 16) & 255) / 255
    let g = Double((value >> 8) & 255) / 255
    let b = Double(value & 255) / 255
    return (0.299 * r + 0.587 * g + 0.114 * b) > 0.62 ? .black : .white
}

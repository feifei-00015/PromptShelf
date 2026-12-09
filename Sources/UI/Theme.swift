import AppKit
import SwiftUI

enum InteractionTiming {
    static let explanationDelay: TimeInterval = 0.5
}

extension Color {
    init(hex: String) {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0xE8A23A
        self.init(red: Double((value >> 16) & 255) / 255,
                  green: Double((value >> 8) & 255) / 255,
                  blue: Double(value & 255) / 255)
    }
}

func color(hex: String) -> Color {
    Color(hex: hex)
}

extension NSColor {
    /// 与 `Color(hex:)` 同一套解析，供 NSTextView 等 AppKit 位置使用。
    convenience init(hex: String, fallback: UInt32 = 0x5DADE2) {
        let value = UInt32(Int(hex.dropFirst(), radix: 16) ?? Int(fallback))
        self.init(red: CGFloat((value >> 16) & 255) / 255,
                  green: CGFloat((value >> 8) & 255) / 255,
                  blue: CGFloat(value & 255) / 255,
                  alpha: 1)
    }
}

private struct AppAccentKey: EnvironmentKey {
    static let defaultValue = color(hex: AppSettings.defaultAccentHex)
}

private struct AppAccentContrastKey: EnvironmentKey {
    static let defaultValue = Color.white
}

extension EnvironmentValues {
    /// 用户在设置里选择的高亮色。所有选中态、链接和强调按钮都应使用它，
    /// 而不是系统 `Color.accentColor`。
    var appAccent: Color {
        get { self[AppAccentKey.self] }
        set { self[AppAccentKey.self] = newValue }
    }

    /// 与 `appAccent` 搭配的对比色，供选中行文字使用。
    var appAccentContrast: Color {
        get { self[AppAccentContrastKey.self] }
        set { self[AppAccentContrastKey.self] = newValue }
    }
}

func colorHex(_ color: Color) -> String {
    let value = NSColor(color).usingColorSpace(.deviceRGB) ?? .orange
    return String(format: "#%02X%02X%02X", Int(value.redComponent * 255),
                  Int(value.greenComponent * 255), Int(value.blueComponent * 255))
}

/// 分支颜色：主线固定蓝色，其余分支按 branch_id 用黄金角散开色相，
/// 同时轻微变化饱和度和亮度，避免分支一多就出现重复颜色。
enum BranchPalette {
    static let mainlineHex = "#5DADE2"

    static func hex(forBranchID id: Int, isMain: Bool) -> String {
        if isMain { return mainlineHex }
        let rawHue = (Double(id) * 0.6180339887498949).truncatingRemainder(dividingBy: 1)
        // 留出一段蓝色色相给主线，避免第 9、17… 个分支看起来像主线蓝。
        let blueGap = 0.10
        let available = 1 - blueGap
        let compressed = rawHue * available
        let hue = compressed < 0.52 ? compressed : compressed + blueGap
        let saturation = 0.55 + Double(id % 3) * 0.07
        let brightness = 0.78 + Double((id / 3) % 2) * 0.06
        let value = NSColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1)
            .usingColorSpace(.deviceRGB)
        guard let value else { return mainlineHex }
        return String(format: "#%02X%02X%02X", Int(value.redComponent * 255),
                      Int(value.greenComponent * 255), Int(value.blueComponent * 255))
    }

    static func branchColor(forBranchID id: Int, isMain: Bool) -> Color {
        color(hex: hex(forBranchID: id, isMain: isMain))
    }
}

/// 标签颜色的确定性映射：同一个标签名始终得到同一种颜色，不需要额外存储。
enum TagStyle {
    static let palette = ["#5DADE2", "#66BB88", "#BF85D5", "#E8A23A", "#E87686", "#4DB6AC", "#9575CD", "#FFB74D"]

    static func color(for tag: String) -> Color {
        Color(hex: hex(for: tag))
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
    @Environment(\.appAccent) private var accent

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body)
            .foregroundStyle(active ? accent : Color.primary)
            .background(active ? accent.opacity(0.18)
                        : configuration.isPressed ? Color.primary.opacity(0.14)
                        : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 5))
    }
}

/// 编辑页与版本预览顶部的操作按钮，和「对照」保持同一套底色、圆角与高度。
struct EditorActionButtonStyle: ButtonStyle {
    var active = false
    var destructive = false
    /// 传 nil 时使用全局高亮色；暂存、上锁等语义按钮可以显式覆盖。
    var tint: Color?
    @Environment(\.appAccent) private var accent
    @Environment(\.isEnabled) private var isEnabled

    private var resolvedTint: Color { tint ?? accent }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout)
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .allowsTightening(true)
            .foregroundStyle(destructive ? Color.white : active ? resolvedTint : Color.primary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(destructive ? Color.red.opacity(configuration.isPressed ? 0.78 : 1)
                        : active ? resolvedTint.opacity(0.18)
                        : configuration.isPressed ? Color.primary.opacity(0.14)
                        : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 6))
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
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

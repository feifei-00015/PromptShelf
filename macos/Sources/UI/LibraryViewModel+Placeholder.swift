import AppKit
import SwiftUI

extension LibraryViewModel {
    // MARK: - 占位符调色板（全局）

    func paletteHex(at index: Int) -> String {
        guard index >= 1, index <= placeholderPalette.count else {
            return placeholderPalette.first ?? PlaceholderPalette.defaults[0]
        }
        return placeholderPalette[index - 1]
    }

    func selectPlaceholderColor(index: Int) {
        guard index >= 1, index <= placeholderPalette.count else { return }
        placeholderActiveIndex = index
        placeholderEditingIndex = index
    }

    func setPlaceholderColor(index: Int, hex: String) {
        guard index >= 0, index < placeholderPalette.count else { return }
        placeholderPalette[index] = hex
    }

    func addPlaceholderColor() {
        guard placeholderPalette.count < PlaceholderPalette.maximum else { return }
        let hue = Double(placeholderPalette.count) / Double(PlaceholderPalette.maximum)
        let color = NSColor(hue: hue, saturation: 0.55, brightness: 0.85, alpha: 1)
        placeholderPalette.append(colorHex(Color(nsColor: color)))
        placeholderActiveIndex = placeholderPalette.count
        placeholderEditingIndex = placeholderPalette.count
    }

    func savePlaceholderPalette() {
        if let data = try? JSONEncoder().encode(placeholderPalette) {
            UserDefaults.standard.set(data, forKey: Self.placeholderPaletteKey)
        }
    }

    static func loadPlaceholderPalette() -> [String] {
        guard let data = UserDefaults.standard.data(forKey: placeholderPaletteKey),
              let decoded = try? JSONDecoder().decode([String].self, from: data),
              !decoded.isEmpty else { return PlaceholderPalette.defaults }
        return Array(decoded.prefix(PlaceholderPalette.maximum))
    }
}

import AppKit
import SwiftUI

/// 界面语言。`rawValue` 同时是 SwiftUI 的 locale 标识和 `.lproj` 目录名。
enum AppLanguage: String, CaseIterable, Identifiable, Codable {
    case english = "en"
    case simplifiedChinese = "zh-Hans"
    case japanese = "ja"
    case korean = "ko"

    var id: String { rawValue }
    var locale: Locale { Locale(identifier: rawValue) }
    /// 语言名称始终用该语言本身显示，避免在设置页里出现看不懂的译名。
    var nativeName: String {
        switch self {
        case .english: "English"
        case .simplifiedChinese: "简体中文"
        case .japanese: "日本語"
        case .korean: "한국어"
        }
    }

    /// 首次启动跟随系统；系统语言不在支持列表内时使用简体中文。
    static var systemDefault: AppLanguage {
        for identifier in Locale.preferredLanguages {
            if identifier.hasPrefix("zh") { return .simplifiedChinese }
            if identifier.hasPrefix("ja") { return .japanese }
            if identifier.hasPrefix("ko") { return .korean }
            if identifier.hasPrefix("en") { return .english }
        }
        return .simplifiedChinese
    }
}

/// 明暗外观。系统模式下跟随 macOS。
enum AppTheme: String, CaseIterable, Identifiable, Codable {
    case system
    case light
    case dark

    var id: String { rawValue }

    /// 作为本地化 key 使用。
    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var systemImage: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

extension Notification.Name {
    static let appLanguageDidChange = Notification.Name("PromptShelf.appLanguageDidChange")
}

/// 设置窗口不在主窗口的视图树里，导出前通过这个轻量闭包同步刷新草稿。
enum PromptFlushCenter {
    static var handler: (() -> Void)?
    static func flush() { handler?() }
}

/// 全局外观偏好。只用 UserDefaults 保存，不写进提示词数据库。
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    static let defaultAccentHex = "#E8A23A"

    private enum Key {
        static let language = "PromptShelf.language"
        static let theme = "PromptShelf.theme"
        static let accent = "PromptShelf.accentHex"
        static let storageFolder = "PromptShelf.storageFolder"
        static let pendingStorageSource = "PromptShelf.storagePendingSource"
    }

    private let defaults: UserDefaults

    @Published var language: AppLanguage {
        didSet {
            guard language != oldValue else { return }
            defaults.set(language.rawValue, forKey: Key.language)
            NotificationCenter.default.post(name: .appLanguageDidChange, object: self)
        }
    }

    @Published var theme: AppTheme {
        didSet {
            guard theme != oldValue else { return }
            defaults.set(theme.rawValue, forKey: Key.theme)
            applyTheme()
        }
    }

    @Published var accentHex: String {
        didSet {
            guard accentHex != oldValue else { return }
            defaults.set(accentHex, forKey: Key.accent)
        }
    }

    /// 用户选择的提示词数据文件夹。nil 表示使用应用支持目录。
    @Published var storageFolderPath: String? {
        didSet {
            guard storageFolderPath != oldValue else { return }
            if let path = storageFolderPath, !path.isEmpty {
                defaults.set(path, forKey: Key.storageFolder)
            } else {
                defaults.removeObject(forKey: Key.storageFolder)
            }
        }
    }

    /// 用户确认更换存储位置后，下一次启动还要从旧库再同步一次，
    /// 这样确认之后继续编辑的内容也不会留在旧位置。
    var pendingStorageSourcePath: String? {
        get { defaults.string(forKey: Key.pendingStorageSource) }
        set {
            if let newValue, !newValue.isEmpty {
                defaults.set(newValue, forKey: Key.pendingStorageSource)
            } else {
                defaults.removeObject(forKey: Key.pendingStorageSource)
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.language = defaults.string(forKey: Key.language)
            .flatMap(AppLanguage.init(rawValue:)) ?? .systemDefault
        self.theme = defaults.string(forKey: Key.theme)
            .flatMap(AppTheme.init(rawValue:)) ?? .system
        let storedAccent = defaults.string(forKey: Key.accent) ?? ""
        self.accentHex = Self.normalizedHex(storedAccent) ?? Self.defaultAccentHex
        self.storageFolderPath = Self.nonEmpty(defaults.string(forKey: Key.storageFolder))
    }

    var locale: Locale { language.locale }

    var storageFolder: URL? {
        storageFolderPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// 当前实际使用的数据库文件夹，用于设置页展示。
    var currentStorageDirectory: URL {
        storageFolder ?? Self.defaultStorageDirectory
    }

    /// 导出的可读提示词固定写到“下载/PromptShelf”，不再混进数据库目录。
    var exportDirectory: URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        return downloads.appendingPathComponent("PromptShelf", isDirectory: true)
    }

    var databaseURL: URL {
        currentStorageDirectory.appendingPathComponent("prompts.sqlite")
    }

    /// 启动时解析数据库位置。自定义文件夹必须已经存在，
    /// 且里面必须已有 prompts.sqlite，避免路径失效时悄悄打开一个空库。
    func resolvedDatabaseURL(override: URL?) throws -> URL {
        if let override { return override }
        guard let folder = storageFolder else { return databaseURL }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw StorageConfigurationError.message(
                AppLocalization.format("存储文件夹不存在：%@", folder.path))
        }
        let url = folder.appendingPathComponent("prompts.sqlite")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw StorageConfigurationError.message(
                AppLocalization.format("存储文件夹里没有 prompts.sqlite：%@", folder.path))
        }
        return url
    }

    /// 启动时先把旧库的最新内容覆盖到新位置，再打开新库。
    /// 如果旧库已经不在了但目标库存在，就直接使用目标库。
    func performPendingStorageMigrationIfNeeded() throws {
        guard let sourcePath = pendingStorageSourcePath, !sourcePath.isEmpty,
              let folder = storageFolder else { return }
        let source = URL(fileURLWithPath: sourcePath)
        let target = folder.appendingPathComponent("prompts.sqlite")
        if source.standardizedFileURL == target.standardizedFileURL {
            pendingStorageSourcePath = nil
            return
        }

        if FileManager.default.fileExists(atPath: source.path) {
            let database = try Database(url: source)
            try database.backup(to: target)
        } else if !FileManager.default.fileExists(atPath: target.path) {
            throw StorageConfigurationError.message(
                AppLocalization.format("存储文件夹里没有 prompts.sqlite：%@", folder.path))
        }
        pendingStorageSourcePath = nil
    }

    var accentColor: Color { color(hex: accentHex) }

    /// 选中态文字颜色：浅色高亮上用黑字，深色高亮上用白字。
    var accentContrast: Color { contrastColor(for: accentHex) }

    /// 主题切换先更新 AppKit 外观，再让 `@Published` 通知 SwiftUI 重绘，
    /// 避免标题栏、独立窗口和正文编辑器抢先一帧用旧外观绘制。
    func setTheme(_ newTheme: AppTheme) {
        guard newTheme != theme else { return }
        NSApplication.shared.appearance = newTheme.appearance
        theme = newTheme
    }

    /// 在应用启动时以及主题变化时调用。`NSApp.appearance` 会同时影响
    /// SwiftUI 窗口、独立窗口和 AppKit 浮动面板；显式刷新已有窗口，
    /// 让标题栏和 AppKit 控件立即跟上，而不是等下一次鼠标事件。
    func applyTheme() {
        let appearance = theme.appearance
        NSApplication.shared.appearance = appearance
        for window in NSApplication.shared.windows {
            window.appearance = appearance
            window.invalidateShadow()
            window.contentView?.needsDisplay = true
        }
    }

    func resetAccent() {
        accentHex = Self.defaultAccentHex
    }

    /// 接受 `#RRGGBB`、`RRGGBB`，大小写均可；其他输入返回 nil。
    static var defaultStorageDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PromptShelf", isDirectory: true)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    static func normalizedHex(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !value.hasPrefix("#") { value = "#" + value }
        guard value.count == 7,
              value.dropFirst().allSatisfy({ $0.isHexDigit }) else { return nil }
        return value
    }
}

/// 本地化文本查询。SwiftUI 的字符串字面量会自动使用环境里的 locale；
/// 这里只服务于 AppKit 控件、窗口标题等拿不到 SwiftUI 环境的位置。
enum StorageConfigurationError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message): message
        }
    }
}

enum AppLocalization {
    static func string(_ key: String, language: AppLanguage = AppSettings.shared.language) -> String {
        guard language != .simplifiedChinese else { return key }
        guard let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }

    static func format(_ key: String, _ args: CVarArg...) -> String {
        String(format: string(key), arguments: args)
    }
}

/// 给窗口根视图统一注入本地化、明暗外观和高亮色。
/// 不在这里使用 `.id(language)`：SwiftUI 会根据 locale 重新解析文本，
/// 避免切换语言时销毁编辑器状态。
struct AppEnvironment<Content: View>: View {
    @ObservedObject private var settings: AppSettings
    private let content: Content

    init(settings: AppSettings = .shared, @ViewBuilder content: () -> Content) {
        self.settings = settings
        self.content = content()
    }

    var body: some View {
        content
            .environment(\.locale, settings.locale)
            .environment(\.appAccent, settings.accentColor)
            .environment(\.appAccentContrast, settings.accentContrast)
            .tint(settings.accentColor)
    }
}
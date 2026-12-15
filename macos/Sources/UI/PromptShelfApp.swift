import AppKit
import Darwin
import SwiftUI

@main
struct PromptShelfApp: App {
    private static var instanceLock: Int32 = -1
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let storeResult: Result<LibraryStore, Error>

    init() {
        // PROMPTSHELF_DATABASE 只用于隔离的冒烟测试，正常启动仍使用应用支持目录。
        let override = ProcessInfo.processInfo.environment["PROMPTSHELF_DATABASE"]
            .map { URL(fileURLWithPath: $0) }
        if override == nil {
            let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("PromptShelf", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let descriptor = Darwin.open(directory.appendingPathComponent("instance.lock").path, O_CREAT | O_RDWR, 0o600)
            if descriptor >= 0 {
                if Darwin.lockf(descriptor, F_TLOCK, 0) != 0 {
                    NSRunningApplication.runningApplications(withBundleIdentifier: "dev.liuliuxinyu.PromptShelf")
                        .first(where: { $0.processIdentifier != getpid() })?
                        .activate(options: .activateAllWindows)
                    Darwin.close(descriptor)
                    Darwin.exit(0)
                }
                Self.instanceLock = descriptor
            }
        }
        let settings = AppSettings.shared
        storeResult = Result {
            try settings.performPendingStorageMigrationIfNeeded()
            let url = try settings.resolvedDatabaseURL(override: override)
            return try LibraryStore(databaseURL: url, seedExampleData: override == nil)
        }
        settings.applyTheme()
    }

    var body: some Scene {
        WindowGroup("PromptShelf") {
            AppEnvironment {
                Group {
                    switch storeResult {
                    case .success(let store):
                        LibraryScreen(store: store)
                    case .failure(let error):
                        ContentUnavailableView("无法打开提示词数据",
                                               systemImage: "externaldrive.badge.exclamationmark",
                                               description: Text(LocalizedStringKey(error.localizedDescription)))
                    }
                }
                .frame(minWidth: 560, minHeight: 290)
            }
        }
        .defaultSize(width: 1180, height: 760)
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .newItem) { }
        }

        Settings {
            SettingsView(settings: AppSettings.shared, store: try? storeResult.get())
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // 在窗口出现前按已保存的偏好设置外观。
        AppSettings.shared.applyTheme()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // ⌘Q 时窗口的 onDisappear 不保证执行，这里兜一次草稿落盘。
        PromptFlushCenter.flush()
    }
}

private struct LibraryScreen: View {
    @StateObject private var model: LibraryViewModel

    init(store: LibraryStore) {
        _model = StateObject(wrappedValue: LibraryViewModel(store: store))
    }

    var body: some View {
        LibraryView(model: model)
            .onAppear { PromptFlushCenter.handler = { model.flush() } }
            .onDisappear { PromptFlushCenter.handler = nil }
    }
}

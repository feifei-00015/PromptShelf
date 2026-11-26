import AppKit
import SwiftUI

@main
struct PromptShelfApp: App {
    private let storeResult: Result<LibraryStore, Error>

    init() {
        // PROMPTSHELF_DATABASE 只用于隔离的冒烟测试，正常启动仍使用应用支持目录。
        let override = ProcessInfo.processInfo.environment["PROMPTSHELF_DATABASE"]
            .map { URL(fileURLWithPath: $0) }
        storeResult = Result { try LibraryStore(databaseURL: override) }
    }

    var body: some Scene {
        WindowGroup("PromptShelf") {
            Group {
                switch storeResult {
                case .success(let store):
                    LibraryScreen(store: store)
                case .failure(let error):
                    ContentUnavailableView("无法打开提示词数据", systemImage: "externaldrive.badge.exclamationmark",
                                           description: Text(error.localizedDescription))
                }
            }
            .frame(minWidth: 980, minHeight: 620)
        }
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .newItem) { }
        }
    }
}

private struct LibraryScreen: View {
    @StateObject private var model: LibraryViewModel

    init(store: LibraryStore) {
        _model = StateObject(wrappedValue: LibraryViewModel(store: store))
    }

    var body: some View {
        LibraryView(model: model)
    }
}
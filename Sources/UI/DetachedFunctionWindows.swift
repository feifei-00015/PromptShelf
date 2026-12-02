import AppKit
import Combine
import SwiftUI

/// 管理被拖出主窗口的右侧功能区页面。每个页面最多一个独立窗口。
/// 页面按钮关闭时只隐藏窗口；位置、大小和窗口偏好都会记住。
final class DetachedFunctionWindowManager: NSObject, NSWindowDelegate {
    private weak var model: LibraryViewModel?
    private var windows: [FunctionPanelPage: NSWindow] = [:]
    private var appIsTerminating = false
    private var terminationObserver: NSObjectProtocol?
    private var languageObserver: AnyCancellable?

    init(model: LibraryViewModel) {
        self.model = model
        super.init()
        languageObserver = NotificationCenter.default.publisher(for: .appLanguageDidChange)
            .sink { [weak self] _ in self?.updateWindowTitles() }
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.appIsTerminating = true
        }
    }

    deinit {
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
        }
    }

    func hasWindow(_ page: FunctionPanelPage) -> Bool {
        windows[page] != nil
    }

    /// 打开或重新显示窗口。按钮关闭时只是隐藏窗口，控制器和位置都保留着，
    /// 所以再次打开会回到原来的地方。
    func open(_ page: FunctionPanelPage) {
        guard let model else { return }
        if let window = windows[page] {
            model.detachedFunctionPages.insert(page)
            present(window)
            return
        }

        let window = makeWindow(page: page, model: model)
        windows[page] = window
        window.delegate = self
        model.detachedFunctionPages.insert(page)
        present(window)
    }

    /// 按钮触发的关闭：隐藏而不是销毁窗口，保留滚动位置和窗口状态。
    func hide(_ page: FunctionPanelPage) {
        guard let model else { return }
        model.detachedFunctionPages.remove(page)
        guard let window = windows[page] else { return }
        model.saveWindowFrame(window.frame, for: page)
        window.orderOut(nil)
    }

    func focus(_ page: FunctionPanelPage) {
        guard let model, let window = windows[page] else { return }
        model.detachedFunctionPages.insert(page)
        present(window)
    }

    func close(_ page: FunctionPanelPage) {
        guard let model else { return }
        model.detachedFunctionPages.remove(page)
        guard let window = windows[page] else { return }
        model.saveWindowFrame(window.frame, for: page)
        window.delegate = nil
        window.close()
        windows[page] = nil
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let page = page(for: window) else { return }
        model?.saveWindowFrame(window.frame, for: page)
        windows[page] = nil
        model?.detachedFunctionPages.remove(page)
        // 用户点红色关闭按钮或按 ⌘W 是真正结束这个窗口实例；
        // 下次点按钮应按第一次打开处理，重新嵌回右侧。
        // 应用退出不走这条重置，窗口方式和位置继续保留。
        if !appIsTerminating {
            model?.forgetWindowPreference(page)
        }
    }

    func windowDidMove(_ notification: Notification) {
        recordFrame(notification)
    }

    func windowDidResize(_ notification: Notification) {
        recordFrame(notification)
    }

    private func recordFrame(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let page = page(for: window) else { return }
        model?.saveWindowFrame(window.frame, for: page)
    }

    private func present(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func page(for window: NSWindow) -> FunctionPanelPage? {
        windows.first(where: { $0.value === window })?.key
            ?? window.identifier.flatMap { FunctionPanelPage(rawValue: $0.rawValue) }
    }

    private static func clamped(_ frame: NSRect, into visible: NSRect) -> NSRect {
        var result = frame
        result.size.width = min(result.size.width, visible.width)
        result.size.height = min(result.size.height, visible.height)
        result.origin.x = min(max(result.origin.x, visible.minX), visible.maxX - result.size.width)
        result.origin.y = min(max(result.origin.y, visible.minY), visible.maxY - result.size.height)
        return result
    }

    private func makeWindow(page: FunctionPanelPage, model: LibraryViewModel) -> NSWindow {
        let size: NSSize = page == .workbench
            ? NSSize(width: 640, height: 700)
            : NSSize(width: 430, height: 620)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered,
                              defer: false)
        window.title = windowTitle(for: page)
        window.identifier = NSUserInterfaceItemIdentifier("PromptShelf.FunctionWindow.\(page.rawValue)")
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = page == .workbench
            ? NSSize(width: 420, height: 420)
            : NSSize(width: 330, height: 400)
        window.contentView = NSHostingView(rootView: AppEnvironment {
            DetachedFunctionPageView(model: model, page: page)
        })
        placeWindow(window, page: page, model: model)
        return window
    }

    private func placeWindow(_ window: NSWindow, page: FunctionPanelPage, model: LibraryViewModel) {
        if let saved = model.savedWindowFrame(for: page),
           let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(saved) }) ?? NSScreen.main {
            // 换过显示器或分辨率后，记住的位置可能大半在屏幕外；夹回可见区域再放。
            window.setFrame(Self.clamped(saved, into: screen.visibleFrame), display: false)
            return
        }

        window.center()
        let reference = NSApp.windows.first(where: {
            $0 !== window && $0.isVisible && !isFunctionWindow($0)
        }) ?? NSApp.mainWindow
        if let reference {
            let origin = NSPoint(x: reference.frame.minX + 34,
                                 y: reference.frame.maxY - window.frame.height - 34)
            window.setFrameOrigin(origin)
        }
        model.saveWindowFrame(window.frame, for: page)
    }

    private func isFunctionWindow(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue.hasPrefix("PromptShelf.FunctionWindow.") == true
    }

    private func windowTitle(for page: FunctionPanelPage) -> String {
        "PromptShelf · " + AppLocalization.string(page.title)
    }

    private func updateWindowTitles() {
        for (page, window) in windows {
            window.title = windowTitle(for: page)
        }
    }
}

private struct DetachedFunctionPageView: View {
    @ObservedObject var model: LibraryViewModel
    let page: FunctionPanelPage

    var body: some View {
        switch page {
        case .versionTree:
            DetachedHistoryPage(model: model)
        case .workbench:
            DetachedWorkbenchPage(model: model)
        case .quickBall:
            DetachedQuickBallPage(model: model)
        case .sync:
            DetachedSyncPage(model: model)
        }
    }
}

private struct DetachedSyncPage: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("同步", systemImage: "wifi").font(.headline)
                Spacer()
                Button("重新嵌入") { model.reembedFunctionPage(.sync) }
                    .buttonStyle(EditorActionButtonStyle())
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            Divider()
            SyncSettingsView(model: model)
        }
        .frame(minWidth: 420, minHeight: 520)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct DetachedHistoryPage: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label(LocalizedStringKey(FunctionPanelPage.versionTree.title),
                      systemImage: FunctionPanelPage.versionTree.systemImage)
                    .font(.headline)
                Spacer()
                if let session = model.activeSession,
                   let prompt = session.selectedPrompt,
                   prompt.deletedAt == nil,
                   session.branches.first(where: { $0.originID == nil })?.tipID != nil {
                    Button {
                        session.selectMainLineTip()
                    } label: {
                        Label("回到主线", systemImage: "arrow.down.to.line")
                    }
                    .buttonStyle(EditorActionButtonStyle())
                }
                Button {
                    model.reembedFunctionPage(.versionTree)
                } label: {
                    Label("重新嵌入", systemImage: "sidebar.right")
                }
                .buttonStyle(EditorActionButtonStyle())
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            Divider()
            FunctionHistoryPage(model: model)
        }
        .frame(minWidth: 320, minHeight: 380)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct DetachedQuickBallPage: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label(LocalizedStringKey(FunctionPanelPage.quickBall.title),
                      systemImage: FunctionPanelPage.quickBall.systemImage)
                    .font(.headline)
                Spacer()
                Button {
                    model.reembedFunctionPage(.quickBall)
                } label: {
                    Label("重新嵌入", systemImage: "sidebar.right")
                }
                .buttonStyle(EditorActionButtonStyle())
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            Divider()
            QuickBallSettingsView(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 420, minHeight: 520)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct DetachedWorkbenchPage: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label(LocalizedStringKey(FunctionPanelPage.workbench.title),
                      systemImage: FunctionPanelPage.workbench.systemImage)
                    .font(.headline)
                Spacer()
                Button("保存工作台") { model.saveWorkbenchNow() }
                    .buttonStyle(EditorActionButtonStyle())
                Button {
                    model.reembedFunctionPage(.workbench)
                } label: {
                    Label("重新嵌入", systemImage: "sidebar.right")
                }
                .buttonStyle(EditorActionButtonStyle())
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            Divider()
            WorkbenchPanel(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 420, minHeight: 420)
        .sheet(isPresented: detachedSaveSheetBinding) {
            SaveWorkbenchSheet(model: model)
        }
        .alert("已保存为新提示词草稿", isPresented: detachedSavedAlertBinding) {
            Button("查看新提示词") {
                if let id = model.workbenchSavedID { model.choosePrompt(id) }
                model.workbenchSavedID = nil
            }
            Button("继续编辑工作台") { model.workbenchSavedID = nil }
        }
    }

    private var detachedSaveSheetBinding: Binding<Bool> {
        Binding(
            get: { model.showSaveWorkbench && model.detachedFunctionPages.contains(.workbench) },
            set: { if !$0 { model.showSaveWorkbench = false } }
        )
    }

    private var detachedSavedAlertBinding: Binding<Bool> {
        Binding(
            get: { model.workbenchSavedID != nil && model.detachedFunctionPages.contains(.workbench) },
            set: { if !$0 { model.workbenchSavedID = nil } }
        )
    }
}

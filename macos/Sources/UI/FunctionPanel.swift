import AppKit
import SwiftUI

/// 右侧功能区可切换的独立页面。
enum FunctionPanelPage: String, CaseIterable, Identifiable, Hashable {
    case versionTree
    case workbench
    case quickBall
    case sync

    var id: String { rawValue }

    var title: String {
        switch self {
        case .versionTree: "版本树"
        case .workbench: "工作台"
        case .quickBall: "快捷球"
        case .sync: "同步"
        }
    }

    var systemImage: String {
        switch self {
        case .versionTree: "arrow.triangle.branch"
        case .workbench: "square.stack.3d.up"
        case .quickBall: "circle.hexagongrid"
        case .sync: "wifi"
        }
    }

    var summary: String {
        switch self {
        case .versionTree: "查看分支、节点与版本历史"
        case .workbench: "把多个提示词模块拼接起来"
        case .quickBall: "设置快捷键，在鼠标旁快速复制提示词"
        case .sync: "设置同步目录并处理远端变更"
        }
    }
}

enum FunctionPanelMetrics {
    static let collapsedWidth: CGFloat = 48
    static let headerHeight: CGFloat = 44
    /// 各页面允许拖到的最窄宽度。工作台卡片更宽，所以下限比版本树高。
    static let minHistoryWidth: CGFloat = 240
    static let minWorkbenchWidth: CGFloat = 320
    static let maxWidth: CGFloat = 900
    /// 版本树与工作台共用的默认宽度：取工作台的最小宽度，
    /// 打开时不占地方，但一进来就能放下工作台卡片；两页仍各自记住拖动后的宽度。
    static let defaultPanelWidth: CGFloat = minWorkbenchWidth
}

private struct SyncStatusIcon: View {
    let status: SyncFolderStatus?
    let hasAttention: Bool
    let defaultColor: Color

    var body: some View {
        Image(systemName: "wifi")
            .foregroundStyle(color)
            .overlay(alignment: .topTrailing) {
                if hasAttention {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.red)
                        .offset(x: 7, y: -6)
                }
            }
    }

    private var color: Color {
        switch status {
        case .green: .green
        case .yellow: .yellow
        case .red: .red
        case nil: defaultColor
        }
    }
}

/// 把页面拖到不同位置时的结果。抽成纯规则，便于直接测试。
enum FunctionPanelDropAction: Equatable {
    case embed
    case detach
    case cancel
}

enum FunctionPanelDropRules {
    static func action(at point: CGPoint, panelRect: CGRect, windowRect: CGRect) -> FunctionPanelDropAction {
        if panelRect.contains(point) { return .embed }
        if windowRect.contains(point) { return .cancel }
        return .detach
    }
}

/// 右侧功能区：没有选中页面时显示工作区选择；选中后显示版本树或工作台。
/// 折叠时不消失，缩成一列只有图标的按钮。
struct FunctionPanelView: View {
    @ObservedObject var model: LibraryViewModel
    let width: CGFloat
    @Environment(\.appAccent) private var accent

    var body: some View {
        Group {
            if model.functionPanelCollapsed {
                collapsedRail
            } else {
                expandedPanel
            }
        }
        .frame(width: model.functionPanelCollapsed
               ? FunctionPanelMetrics.collapsedWidth : width)
        .frame(maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .leading) {
            if model.functionPanelCollapsed {
                Rectangle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(width: 0.5)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - 展开

    private var expandedPanel: some View {
        VStack(spacing: 0) {
            header
            Divider()
            pageContent
        }
        .overlay {
            if model.functionDropHighlight {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(accent, lineWidth: 2)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            ForEach(FunctionPanelPage.allCases) { page in
                pageTab(page)
            }
            Spacer(minLength: 2)
            Button {
                model.collapseFunctionPanel()
            } label: {
                Image(systemName: "sidebar.right")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ExplorerIconButtonStyle())
            .help("折叠右侧功能区")
            .accessibilityLabel("折叠右侧功能区")
        }
        .padding(.horizontal, 9)
        .frame(height: FunctionPanelMetrics.headerHeight)
    }

    private func pageTab(_ page: FunctionPanelPage) -> some View {
        let active = model.isFunctionPageActive(page)
        let windowed = model.isFunctionPageWindowed(page)
        return HStack(spacing: 4) {
            if page == .sync {
                SyncStatusIcon(status: model.syncStatus, hasAttention: model.syncHasAttention,
                               defaultColor: active ? accent : .primary)
            } else {
                Image(systemName: page.systemImage)
            }
            if windowed {
                Image(systemName: "rectangle.on.rectangle")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(active ? accent : Color.secondary)
            }
        }
        .font(.callout)
        .lineLimit(1)
        .minimumScaleFactor(0.72)
        .allowsTightening(true)
        .foregroundStyle(active ? accent : Color.primary)
        .frame(width: 30, height: 26)
        .background(active ? accent.opacity(0.18) : Color.primary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .overlay {
            FunctionPageInteractionSurface(page: page, model: model)
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch model.functionPage {
        case .versionTree:
            FunctionHistoryPage(model: model)
        case .workbench:
            WorkbenchPanel(model: model)
        case .quickBall:
            QuickBallSettingsView(model: model)
        case .sync:
            SyncSettingsView(model: model)
        case nil:
            FunctionWorkspaceChooser(model: model)
        }
    }

    // MARK: - 折叠

    private var collapsedRail: some View {
        VStack(spacing: 7) {
            Button {
                model.expandFunctionPanel()
            } label: {
                Image(systemName: "sidebar.right")
                    .frame(width: 30, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ExplorerIconButtonStyle())
            .help("展开右侧功能区")
            .accessibilityLabel("展开右侧功能区")

            Divider().padding(.horizontal, 8)

            ForEach(FunctionPanelPage.allCases) { page in
                let active = model.isFunctionPageActive(page)
                let windowed = model.isFunctionPageWindowed(page)
                Group {
                    if page == .sync {
                        SyncStatusIcon(status: model.syncStatus, hasAttention: model.syncHasAttention,
                                       defaultColor: active ? accent : .primary)
                    } else {
                        Image(systemName: page.systemImage)
                    }
                }
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(active ? accent : Color.primary)
                    .frame(width: 30, height: 30)
                    .background(active ? accent.opacity(0.18) : Color.primary.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                    .overlay {
                        FunctionPageInteractionSurface(page: page, model: model)
                    }
                    .overlay(alignment: .topTrailing) {
                        if windowed {
                            Circle()
                                .fill(active ? accent : Color.secondary.opacity(0.65))
                                .frame(width: 5, height: 5)
                                .padding(4)
                                .allowsHitTesting(false)
                        }
                    }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if model.functionDropHighlight {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(accent, lineWidth: 2)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
    }

}

/// 没有选中页面时的“选择工作区”页面。
struct FunctionWorkspaceChooser: View {
    @ObservedObject var model: LibraryViewModel
    @Environment(\.appAccent) private var accent

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 7) {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 25, weight: .light))
                    .foregroundStyle(.secondary)
                Text("选择工作区")
                    .font(.title3.weight(.semibold))
                Text("单击卡片打开；第一次会嵌在右侧，拖出过窗口后会在上次的窗口位置重新打开。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
            }
            .padding(.top, 26)

            VStack(spacing: 10) {
                ForEach(FunctionPanelPage.allCases) { page in
                    choiceCard(page)
                }
            }
            .padding(.horizontal, 12)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func choiceCard(_ page: FunctionPanelPage) -> some View {
        let active = model.isFunctionPageActive(page)
        let windowed = model.isFunctionPageWindowed(page)
        let subtitle: String
        if active {
            subtitle = "已在独立窗口中打开，单击隐藏窗口"
        } else if windowed {
            subtitle = "单击将在上次的窗口位置重新打开"
        } else {
            subtitle = page.summary
        }
        return HStack(spacing: 10) {
            Group {
                if page == .sync {
                    SyncStatusIcon(status: model.syncStatus, hasAttention: model.syncHasAttention,
                                   defaultColor: active ? accent : .primary)
                } else {
                    Image(systemName: page.systemImage)
                }
            }
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(active ? accent : Color.primary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(LocalizedStringKey(page.title)).font(.callout.weight(.semibold))
                    if windowed {
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.caption2)
                            .foregroundStyle(active ? accent : Color.secondary)
                    }
                }
                Text(LocalizedStringKey(subtitle))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .background(active ? accent.opacity(0.10) : Color.primary.opacity(0.045),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(active ? accent.opacity(0.45) : Color.primary.opacity(0.07),
                        lineWidth: 0.8)
        )
        .contentShape(Rectangle())
        .overlay {
            FunctionPageInteractionSurface(page: page, model: model)
        }
    }
}

/// 版本树页面：没有打开的提示词、或提示词在垃圾桶里时给出明确状态，
/// 不再留下空白面板。
struct FunctionHistoryPage: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        if let session = model.activeSession {
            HistoryPane(session: session)
        } else if model.store.prompts.contains(where: { $0.deletedAt == nil }) {
            ContentUnavailableView("选择提示词", systemImage: "arrow.triangle.branch",
                                   description: Text("在左侧选择一个提示词后，这里会显示它的版本树。"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.store.prompts.contains(where: { $0.deletedAt != nil }) {
            ContentUnavailableView("提示词都在垃圾桶中", systemImage: "trash",
                                   description: Text("恢复提示词后可以继续查看版本树。"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("还没有提示词", systemImage: "doc.badge.plus",
                                   description: Text("在左侧新建提示词并提交后，这里会显示版本树。"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// 页面按钮本身既是点击按钮，也是拖动起点：不再单独显示三条横线的手柄。
/// 用 AppKit 捕获整个拖动过程，才能在松手时判断指针落在功能区还是窗口外。
struct FunctionPageInteractionSurface: NSViewRepresentable {
    let page: FunctionPanelPage
    let model: LibraryViewModel

    func makeNSView(context: Context) -> FunctionPageInteractionView {
        let view = FunctionPageInteractionView()
        view.page = page
        view.model = model
        view.refresh()
        return view
    }

    func updateNSView(_ view: FunctionPageInteractionView, context: Context) {
        view.page = page
        view.model = model
        view.refresh()
    }
}

final class FunctionPageInteractionView: NSView {
    var page: FunctionPanelPage = .versionTree
    var model: LibraryViewModel?

    private var previewPanel: NSPanel?
    private var cursorPushed = false
    private var languageObserver: NSObjectProtocol?
    private var hoverTask: DispatchWorkItem?
    private var hoverPopover: NSPopover?
    private var hoverTrackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        languageObserver = NotificationCenter.default.addObserver(
            forName: .appLanguageDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refresh()
        }
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        languageObserver = NotificationCenter.default.addObserver(
            forName: .appLanguageDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refresh()
        }
    }


    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hoverTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.window != nil else { return }
            let popover = NSPopover()
            popover.behavior = .semitransient
            popover.contentSize = NSSize(width: 110, height: 34)
            popover.contentViewController = NSHostingController(rootView:
                Text(LocalizedStringKey(self.page.title)).font(.caption).padding(8))
            popover.show(relativeTo: self.bounds, of: self, preferredEdge: .minY)
            self.hoverPopover = popover
        }
        hoverTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + InteractionTiming.explanationDelay, execute: task)
    }

    override func mouseExited(with event: NSEvent) {
        hoverTask?.cancel()
        hoverTask = nil
        hoverPopover?.close()
        hoverPopover = nil
    }

    func refresh() {
        guard let model else { return }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(AppLocalization.string(page.title))
        if model.detachedFunctionPages.contains(page) {
            toolTip = nil
            setAccessibilityHelp(AppLocalization.string("当前在独立窗口中打开。单击隐藏，拖到右侧功能区可嵌回。"))
        } else if model.functionPage == page {
            toolTip = nil
            setAccessibilityHelp(AppLocalization.string("当前在右侧功能区打开。单击关闭，拖出主窗口可独立打开。"))
        } else if model.preferredWindowPages.contains(page) {
            toolTip = nil
            setAccessibilityHelp(AppLocalization.string("单击会在上次的窗口位置打开；拖到右侧功能区可嵌回。"))
        } else {
            toolTip = nil
            setAccessibilityHelp(AppLocalization.string("第一次单击会嵌在右侧功能区；拖出主窗口可独立打开。"))
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let model else { return nil }
        let menu = NSMenu()
        let activeWindow = model.detachedFunctionPages.contains(page)
        let activeEmbedded = model.functionPage == page
        let windowed = model.preferredWindowPages.contains(page)

        if activeWindow {
            menu.addItem(menuItem(AppLocalization.string("隐藏窗口"), #selector(menuToggle)))
        } else if windowed {
            menu.addItem(menuItem(AppLocalization.string("在独立窗口打开"), #selector(menuToggle)))
        } else if activeEmbedded {
            menu.addItem(menuItem(AppLocalization.string("关闭页面"), #selector(menuToggle)))
            menu.addItem(menuItem(AppLocalization.string("在独立窗口打开"), #selector(menuDetach)))
        } else {
            menu.addItem(menuItem(AppLocalization.string("在功能区打开"), #selector(menuToggle)))
            menu.addItem(menuItem(AppLocalization.string("在独立窗口打开"), #selector(menuDetach)))
        }
        if activeWindow || windowed {
            menu.addItem(NSMenuItem.separator())
            menu.addItem(menuItem(AppLocalization.string("嵌回右侧功能区"), #selector(menuReembed)))
        }
        return menu
    }

    private func menuItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func menuToggle() { model?.toggleFunctionPage(page) }
    @objc private func menuDetach() { model?.detachFunctionPage(page) }
    @objc private func menuReembed() { model?.reembedFunctionPage(page) }

    override func accessibilityPerformPress() -> Bool {
        guard let model else { return false }
        model.toggleFunctionPage(page)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        mouseExited(with: event)
        guard let window, let model else { return }
        let start = NSEvent.mouseLocation
        var didDrag = false

        // 直接跟到 leftMouseUp：即使指针拖出窗口甚至拖到别的应用上方，
        // 也能在松手时拿到屏幕坐标。
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let point = NSEvent.mouseLocation
            if !didDrag, hypot(point.x - start.x, point.y - start.y) >= 4 {
                didDrag = true
                beginPreview()
                if !cursorPushed {
                    NSCursor.closedHand.push()
                    cursorPushed = true
                }
            }
            if didDrag {
                movePreview(to: point)
                model.setFunctionDropHighlight(model.functionPanelScreenRect(for: window)?.contains(point) ?? false)
            }
            if next.type == .leftMouseUp { break }
        }

        finishDrag(didDrag: didDrag, at: NSEvent.mouseLocation, window: window, model: model)
    }

    private func finishDrag(didDrag: Bool, at point: NSPoint, window: NSWindow, model: LibraryViewModel) {
        closePreview()
        if cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
        model.setFunctionDropHighlight(false)

        if !didDrag {
            model.toggleFunctionPage(page)
            return
        }
        let panelRect = model.functionPanelScreenRect(for: window)
        guard let content = window.contentView else { return }
        let windowRect = window.convertToScreen(content.convert(content.bounds, to: nil))
        let action = FunctionPanelDropRules.action(at: point,
                                                   panelRect: panelRect ?? .zero,
                                                   windowRect: windowRect)
        switch action {
        case .embed:
            model.selectFunctionPage(page)
        case .detach:
            model.detachFunctionPage(page)
        case .cancel:
            break
        }
    }

    private func beginPreview() {
        let host = NSHostingView(rootView: AnyView(AppEnvironment { FunctionDragPreview(page: page) }))
        host.layoutSubtreeIfNeeded()
        var size = host.fittingSize
        if size.width < 120 { size.width = 120 }
        if size.height < 32 { size.height = 32 }

        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = host
        panel.setContentSize(size)
        panel.alphaValue = 0.97
        panel.orderFrontRegardless()

        previewPanel = panel
    }

    private func movePreview(to point: NSPoint) {
        guard let panel = previewPanel else { return }
        let size = panel.frame.size
        let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = point.x + 14
        var y = point.y - size.height / 2
        if x + size.width > visible.maxX { x = point.x - size.width - 14 }
        if x < visible.minX { x = visible.minX + 6 }
        if y + size.height > visible.maxY { y = visible.maxY - size.height - 6 }
        if y < visible.minY { y = visible.minY + 6 }
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func closePreview() {
        previewPanel?.orderOut(nil)
        previewPanel?.contentView = nil
        previewPanel = nil
    }

    deinit {
        hoverTask?.cancel()
        hoverPopover?.close()
        if let languageObserver {
            NotificationCenter.default.removeObserver(languageObserver)
        }
        closePreview()
    }
}

private struct FunctionDragPreview: View {
    let page: FunctionPanelPage
    @Environment(\.appAccent) private var accent

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: page.systemImage)
                .foregroundStyle(accent)
            Text(LocalizedStringKey(page.title))
                .font(.callout.weight(.medium))
            Image(systemName: "rectangle.on.rectangle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
    }
}

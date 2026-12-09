import AppKit
import Carbon.HIToolbox
import SwiftUI

/// 快捷球的悬浮面板：不抢焦点、浮在所有窗口之上，出现在鼠标附近。
final class QuickBallPanel: NSPanel {
    init(size: CGSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    /// 不激活 PromptShelf：点击由自绘命中层处理，不需要成为 key window。
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 管理快捷球的全局快捷键、扇形卡片环、点击外部关闭与复制动作。
final class QuickBallController {
    private weak var model: LibraryViewModel?
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var panel: QuickBallPanel?
    private var previousApp: NSRunningApplication?
    private var panelHotKeys: [EventHotKeyRef] = []
    private var monitors: [Any] = []

    private var items: [QuickBallRingItem] = []
    private var windowSize = CGSize(width: 380, height: 200)
    private var languageObserver: NSObjectProtocol?
    let selection = QuickBallSelection()

    init(model: LibraryViewModel) {
        self.model = model
        languageObserver = NotificationCenter.default.addObserver(
            forName: .appLanguageDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            self?.syncHotKey()
        }
    }

    // MARK: - 生命周期

    /// 启动时调用：按当前设置注册快捷键。
    func start() {
        syncHotKey()
    }

    /// 设置变化后重新注册；关闭快捷球或快捷键无效时不注册。
    func syncHotKey() {
        unregisterHotKey()
        guard let model else { return }
        guard NSApp != nil else { return }
        guard model.quickBall.enabled, model.quickBall.hotkey.isValid else {
            model.quickBallHotkeyError = nil
            return
        }

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), quickBallHotKeyHandler, 1,
                            &eventType, pointer, &eventHandlerRef)

        let hotKeyID = EventHotKeyID(signature: OSType(0x51534C42), id: 1) // 'QSLB'
        let status = RegisterEventHotKey(UInt32(model.quickBall.hotkey.keyCode),
                                         carbonModifiers(model.quickBall.hotkey.modifiers),
                                         hotKeyID,
                                         GetApplicationEventTarget(),
                                         0,
                                         &hotKeyRef)
        if status == noErr {
            model.quickBallHotkeyError = nil
            // 面板开着时改设置会先把临时热键注销掉，这里补注册，否则本次面板 Esc / 数字键失效。
            if panel != nil { registerPanelKeys() }
        } else {
            hotKeyRef = nil
            model.quickBallHotkeyError = status == eventHotKeyExistsErr
                ? AppLocalization.string("这个快捷键已被系统或其他应用占用，请换一个组合。")
                : AppLocalization.format("无法注册快捷键（错误码 %d）。", status)
        }
    }

    private func unregisterHotKey() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        unregisterPanelKeys()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    // MARK: - 显示与关闭

    func toggle() {
        if panel != nil {
            hide()
        } else {
            show(at: NSEvent.mouseLocation)
        }
    }

    func show(at point: NSPoint) {
        guard let model, model.quickBall.enabled else { return }
        hide()
        previousApp = NSWorkspace.shared.frontmostApplication

        items = QuickBallRingLayout.items(settings: model.quickBall, prompts: model.store.prompts)
        selection.index = items.isEmpty ? nil : 0

        // 没有栏位时不弹一个空环：直接把用户带到快捷球设置页，避免看起来“打不开”。
        guard !items.isEmpty else {
            openSettings()
            return
        }
        let side = QuickBallRingLayout.windowSize(count: items.count)
        windowSize = CGSize(width: side, height: side)

        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var origin = NSPoint(x: point.x - windowSize.width / 2,
                             y: point.y - windowSize.height / 2)
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - windowSize.width - 8)
        origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - windowSize.height - 8)

        let view = QuickBallRingView(selection: selection, items: items, size: windowSize)
        let host = NSHostingView(rootView: AppEnvironment { view })
        host.frame = NSRect(origin: .zero, size: windowSize)

        let container = NSView(frame: NSRect(origin: .zero, size: windowSize))
        container.addSubview(host)
        let hitView = QuickBallHitView(frame: NSRect(origin: .zero, size: windowSize))
        hitView.onMove = { [weak self] point in self?.hover(at: point) }
        hitView.onClick = { [weak self] point in self?.click(at: point) }
        container.addSubview(hitView)

        let panel = QuickBallPanel(size: windowSize)
        panel.contentView = container
        panel.setFrame(NSRect(origin: origin, size: windowSize), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }

        self.panel = panel
        registerPanelKeys()
        installMonitors()
    }

    func hide() {
        guard let panel else {
            removeMonitors()
            return
        }
        panel.orderOut(nil)
        panel.contentView = nil
        self.panel = nil
        unregisterPanelKeys()
        removeMonitors()
    }

    // MARK: - 命中与动作

    private func hover(at point: CGPoint) {
        guard !items.isEmpty else {
            selection.index = nil
            return
        }
        guard let index = QuickBallRingLayout.hitTest(point: point,
                                                      count: items.count,
                                                      in: windowSize,
                                                      selected: selection.index)
        else { return }
        if selection.index != index { selection.index = index }
    }

    private func click(at point: CGPoint) {
        guard !items.isEmpty else {
            openSettings()
            return
        }
        guard let index = QuickBallRingLayout.hitTest(point: point,
                                                      count: items.count,
                                                      in: windowSize,
                                                      selected: selection.index)
        else {
            hide()
            return
        }
        pick(index)
    }

    func pick(_ index: Int) {
        guard items.indices.contains(index), let model else { return }
        let slot = items[index].slot
        guard model.copyQuickBallSlot(slot) else {
            NSSound.beep()
            return
        }
        let target = previousApp
        hide()
        restoreFocus(to: target)
    }

    private func pickSlot(_ number: Int) {
        guard let index = items.firstIndex(where: { $0.displayNumber == number }) else {
            NSSound.beep()
            return
        }
        pick(index)
    }

    private func moveSelection(_ delta: Int) {
        guard !items.isEmpty else { return }
        let current = selection.index ?? 0
        selection.index = (current + delta + items.count) % items.count
    }

    private func openSettings() {
        hide()
        guard let model else { return }
        model.expandFunctionPanel()
        model.selectFunctionPage(.quickBall)
        NSApp.activate(ignoringOtherApps: true)
        (NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }))?.makeKeyAndOrderFront(nil)
    }

    /// 点击悬浮面板会让 AppKit 激活 PromptShelf（非激活面板也不总能挡住）。
    /// 只在确实抢走了前台时，才把前台还给用户原来的应用；用键盘复制时不会激活，
    /// 这里也就不会多此一举地切走。
    private func restoreFocus(to app: NSRunningApplication?) {
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for delay in [0.05, 0.25, 0.6, 1.0, 1.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ownPID else { return }
                app.activate()
            }
        }
    }

    // MARK: - 热键分发

    func handleHotKey(id: UInt32) {
        switch id {
        case 1:
            toggle()
        case 100...109:
            let digit = Int(id) - 100
            pickSlot(digit == 9 ? 10 : digit + 1)
        case 200:
            hide()
        case 303:
            moveSelection(1)
        case 306:
            moveSelection(-1)
        case 302:
            if let index = selection.index { pick(index) }
        default:
            break
        }
    }

    // MARK: - 点击外部 / Esc 关闭

    private func installMonitors() {
        removeMonitors()

        let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            self?.hideIfClickOutside()
        }
        if let global { monitors.append(global) }

        let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.hideIfClickOutside()
            return event
        }
        if let local { monitors.append(local) }
    }

    /// 快捷球显示期间临时注册 Esc、1–0、方向键、Tab 和回车：
    /// 面板不抢焦点，本地监听收不到按键，用零修饰的全局热键才能响应。
    private func registerPanelKeys() {
        unregisterPanelKeys()
        guard NSApp != nil else { return }
        // 方向键被系统保留给焦点/滚动，RegisterEventHotKey 收不到；
        // 所以切换选中用 Tab / ⇧Tab。
        let keyCodes: [(UInt32, UInt32, UInt32)] = [
            (18, 0, 100), (19, 0, 101), (20, 0, 102), (21, 0, 103), (23, 0, 104),
            (22, 0, 105), (26, 0, 106), (28, 0, 107), (25, 0, 108), (29, 0, 109),
            (UInt32(kVK_Escape), 0, 200),
            (UInt32(kVK_Return), 0, 302),
            (UInt32(kVK_Tab), 0, 303),
            (UInt32(kVK_Tab), UInt32(shiftKey), 306)
        ]
        for (code, modifiers, id) in keyCodes {
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: OSType(0x51534C42), id: id)
            if RegisterEventHotKey(code, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref) == noErr,
               let ref {
                panelHotKeys.append(ref)
            }
        }
    }

    private func unregisterPanelKeys() {
        for ref in panelHotKeys { UnregisterEventHotKey(ref) }
        panelHotKeys.removeAll()
    }

    private func hideIfClickOutside() {
        guard let panel else { return }
        guard !panel.frame.contains(NSEvent.mouseLocation) else { return }
        hide()
    }

    private func removeMonitors() {
        for monitor in monitors {
            NSEvent.removeMonitor(monitor)
        }
        monitors.removeAll()
    }

    deinit {
        if let languageObserver {
            NotificationCenter.default.removeObserver(languageObserver)
        }
        unregisterHotKey()
        removeMonitors()
        panel?.orderOut(nil)
    }
}

// MARK: - Carbon 热键

private let quickBallHotKeyHandler: EventHandlerUPP = { _, event, userData in
    guard let userData else { return noErr }
    var hotKeyID = EventHotKeyID()
    if let event {
        GetEventParameter(event,
                          EventParamName(kEventParamDirectObject),
                          EventParamType(typeEventHotKeyID),
                          nil,
                          MemoryLayout<EventHotKeyID>.size,
                          nil,
                          &hotKeyID)
    }
    let controller = Unmanaged<QuickBallController>.fromOpaque(userData).takeUnretainedValue()
    let id = hotKeyID.id
    DispatchQueue.main.async { controller.handleHotKey(id: id) }
    return noErr
}

private func carbonModifiers(_ modifiers: QuickBallModifiers) -> UInt32 {
    var result: UInt32 = 0
    if modifiers.contains(.command) { result |= UInt32(cmdKey) }
    if modifiers.contains(.option) { result |= UInt32(optionKey) }
    if modifiers.contains(.control) { result |= UInt32(controlKey) }
    if modifiers.contains(.shift) { result |= UInt32(shiftKey) }
    return result
}

// MARK: - 点击命中层

/// 盖在 SwiftUI 画面上的透明 AppKit 视图：第一次点击就能命中，
/// 不需要激活 PromptShelf（SwiftUI 按钮会让应用抢焦点，所以卡片本身不接收点击）。
final class QuickBallHitView: NSView {
    var onMove: ((CGPoint) -> Void)?
    var onClick: ((CGPoint) -> Void)?
    private var trackingAreaRef: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        onMove?(swiftUIPoint(for: event))
    }

    override func mouseDown(with event: NSEvent) {
        onClick?(swiftUIPoint(for: event))
    }

    override func rightMouseDown(with event: NSEvent) {
        onClick?(CGPoint(x: -1, y: -1))
    }

    /// SwiftUI 的坐标系是左上角原点；AppKit 视图坐标是左下角原点。
    private func swiftUIPoint(for event: NSEvent) -> CGPoint {
        let local = convert(event.locationInWindow, from: nil)
        return CGPoint(x: local.x, y: bounds.height - local.y)
    }
}

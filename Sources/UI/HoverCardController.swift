import AppKit
import SwiftUI

private struct HoverCardShell: View {
    let content: AnyView
    @State private var shown = false

    var body: some View {
        content
            .scaleEffect(shown ? 1 : 0.92)
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : -3)
            .onAppear {
                DispatchQueue.main.async {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                        shown = true
                    }
                }
            }
    }
}

/// 悬停卡片使用一个不抢焦点、忽略鼠标事件的浮动面板。
/// 这样卡片出现时不会挡住节点点击，也不会让第一次点击变成“激活窗口”。
final class HoverCardController: ObservableObject {
    private var panel: NSPanel?
    private var hosting: NSHostingView<AnyView>?
    private var hideGeneration = 0

    func show(_ content: AnyView, near point: CGPoint) {
        hideGeneration += 1
        let host = NSHostingView(rootView: AnyView(HoverCardShell(content: content)))
        host.layoutSubtreeIfNeeded()
        var size = host.fittingSize
        if size.width < 80 { size.width = 248 }
        if size.height < 40 { size.height = 120 }

        let panel = self.panel ?? makePanel()
        self.hosting = host
        panel.contentView = host
        panel.setContentSize(size)

        let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = point.x + 18
        var y = point.y - size.height - 8
        if x + size.width > visible.maxX { x = point.x - size.width - 18 }
        if x < visible.minX { x = visible.minX + 8 }
        if y < visible.minY { y = point.y + 18 }
        if y + size.height > visible.maxY { y = visible.maxY - size.height - 8 }
        let target = NSPoint(x: x, y: y)
        let wasVisible = panel.isVisible
        if wasVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrameOrigin(target)
                panel.animator().alphaValue = 1
            }
        } else {
            panel.setFrameOrigin(target)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }

    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        hideGeneration += 1
        let generation = hideGeneration
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        } completionHandler: {
            if generation == self.hideGeneration {
                panel.orderOut(nil)
                panel.alphaValue = 1
            }
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 248, height: 160),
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
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.panel = panel
        return panel
    }
}

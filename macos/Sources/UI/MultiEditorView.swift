import SwiftUI

/// 多开的提示词编辑区：正常点击单开，拖到分隔条才拆出新窗格。
/// 分隔条同时是拖动窗格手柄后的落点，用来自由调整左右顺序。
struct MultiEditorView: View {
    @ObservedObject var model: LibraryViewModel

    private let gutterWidth: CGFloat = 12

    var body: some View {
        if model.sessions.isEmpty {
            ContentUnavailableView("选择提示词", systemImage: "rectangle.split.2x1",
                                   description: Text("点击左侧提示词会在这里打开。"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { geometry in
                let count = max(model.sessions.count, 1)
                let available = geometry.size.width - CGFloat(count + 1) * gutterWidth
                let paneWidth = count == 1 ? max(0, available) : max(360, available / CGFloat(count))
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: model.sessions.count > 1) {
                        HStack(spacing: 0) {
                            ForEach(Array(model.sessions.enumerated()), id: \.element.id) { index, session in
                                EditorDropGutter(model: model, index: index, width: gutterWidth, showsLine: index > 0)
                                EditorPane(model: model, session: session, shortWindow: geometry.size.height <= 540,
                                           onActivate: {
                                               if model.activeSessionID != session.id { model.activateSession(session) }
                                           },
                                           onClose: { model.closeSession(session) })
                                    .frame(width: paneWidth)
                                    .id(session.id)
                            }
                            EditorDropGutter(model: model, index: model.sessions.count, width: gutterWidth, showsLine: false)
                        }
                    }
                    .onChange(of: geometry.size.width) { _, _ in
                        if count > 1, let id = model.activeSessionID {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                    .onChange(of: model.activeSessionID) { _, id in
                        guard let id else { return }
                        DispatchQueue.main.async {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                proxy.scrollTo(id, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }
}

/// 窗格之间的拖动落点：提示词落在这里会拆出新窗格，窗格手柄落在这里会调整顺序。
private struct EditorDropGutter: View {
    @ObservedObject var model: LibraryViewModel
    @Environment(\.appAccent) private var accent
    let index: Int
    let width: CGFloat
    let showsLine: Bool
    @State private var targeted = false

    var body: some View {
        ZStack {
            Color.clear
            if showsLine || targeted {
                Rectangle()
                    .fill(targeted ? accent : Color.black.opacity(0.75))
                    .frame(width: 1)
            }
        }
        .frame(width: width)
        .contentShape(Rectangle())
            .dropDestination(for: String.self) { payloads, _ in
                guard let payload = payloads.first else { return false }
                if let id = DragPayload.promptID(from: payload) {
                    model.splitPrompt(id, at: index)
                    return true
                }
                if payload.hasPrefix("pane:"),
                   let id = UUID(uuidString: String(payload.dropFirst(5))) {
                    model.moveSession(id, to: index)
                    return true
                }
                return false
            } isTargeted: { targeted = $0 }
            .help("拖到这里分屏或调整窗格左右顺序")
    }
}

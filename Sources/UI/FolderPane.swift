import SwiftUI

struct FolderPane: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader("文件夹", systemImage: "folder") {
                Button { model.folderName = ""; model.sheet = .newFolder } label: { Image(systemName: "plus") }
                    .help("新建文件夹")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    Button {
                        model.showingTrash = false
                        model.folderID = nil
                    } label: {
                        Label("全部提示词", systemImage: "tray.full")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(FolderButtonStyle(selected: model.folderID == nil && !model.showingTrash))

                    ForEach(model.store.folders.filter { $0.parentID == nil }) { folder in
                        FolderRow(folder: folder, folders: model.store.folders, selectedID: $model.folderID)
                    }

                    Divider().padding(.vertical, 5)

                    Button {
                        model.showingTrash = true
                        model.folderID = nil
                        model.promptID = nil
                    } label: {
                        Label("垃圾桶（\(model.store.prompts.filter { $0.deletedAt != nil }.count)）", systemImage: "trash")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(FolderButtonStyle(selected: model.showingTrash))
                }
                .padding(8)
            }
            Divider()
            HStack {
                if model.showingTrash {
                    Text("垃圾桶").foregroundStyle(.secondary)
                } else if let folder = model.store.folders.first(where: { $0.id == model.folderID }) {
                    Text(folder.name).lineLimit(1).foregroundStyle(.secondary)
                } else {
                    Text("\(model.store.prompts.filter { $0.deletedAt == nil }.count) 个提示词").foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    Button("新建文件夹") { model.folderName = ""; model.sheet = .newFolder }
                    if model.folderID != nil {
                        Button("重命名文件夹") {
                            model.folderName = model.store.folders.first { $0.id == model.folderID }?.name ?? ""
                            model.sheet = .renameFolder
                        }
                        Button("删除文件夹", role: .destructive) { model.confirmDeleteFolder = true }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .frame(width: 24)
            }
            .font(.caption)
            .padding(10)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }
}
import Foundation

extension LibraryViewModel {
    // MARK: - 垃圾桶与文件夹

    func trashPrompt(_ id: Int) {
        if promptID == id { saveMetadataNow() }
        if promptID == id && hasChanges && !saveDraft() { return }
        perform {
            try store.trashPrompt(id)
            if promptID == id { promptID = nil }
        }
    }

    func restorePrompt(_ id: Int) {
        perform {
            try store.restorePrompt(id)
            if promptID == id { promptID = nil }
        }
    }

    func purgePrompt(_ id: Int) {
        perform {
            try store.deletePrompt(id)
            if promptID == id { promptID = nil }
            confirmPurgePromptID = nil
        }
    }

    func movePrompt(_ id: Int, to folderID: Int?) {
        if let folderID { expandedFolders.insert(folderID) }
        perform { try store.movePrompt(id, to: folderID) }
    }

    func moveFolder(_ id: Int, to parentID: Int?) {
        if let parentID { expandedFolders.insert(parentID) }
        perform { try store.moveFolder(id, to: parentID) }
    }

    /// 处理资源管理器内部的拖放：提示词或文件夹移动到目标文件夹，nil 表示根目录。
    @discardableResult
    func dropExplorerPayload(_ payloads: [String], into folderID: Int?) -> Bool {
        guard let payload = payloads.first else { return false }
        if payload.hasPrefix("prompt:"), let id = Int(payload.dropFirst(7)) {
            guard store.prompts.contains(where: { $0.id == id }) else { return false }
            guard store.prompts.first(where: { $0.id == id })?.folderID != folderID else { return false }
            movePrompt(id, to: folderID)
            return true
        }
        if payload.hasPrefix("folder:"), let id = Int(payload.dropFirst(7)) {
            guard id != folderID, store.folders.contains(where: { $0.id == id }) else { return false }
            if let folderID, isFolder(folderID, inside: id) {
                errorMessage = "不能把文件夹移动到自己的子文件夹"
                return false
            }
            moveFolder(id, to: folderID)
            return true
        }
        return false
    }

    private func isFolder(_ folderID: Int, inside ancestorID: Int) -> Bool {
        var cursor: Int? = folderID
        while let id = cursor {
            if id == ancestorID { return true }
            cursor = store.folders.first(where: { $0.id == id })?.parentID
        }
        return false
    }

    func deleteSelectedFolder() {
        guard let folderID else { return }
        saveMetadataNow()
        let selectedWasInside = selectedPrompt?.folderID.map { isFolder($0, inside: folderID) } ?? false
        do {
            try store.trashFolder(folderID)
            expandedFolders.remove(folderID)
            self.folderID = nil
            if selectedWasInside { promptID = nil }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - 垃圾桶（文件夹与提示词）

    var trashRootFolders: [Folder] {
        store.trashedFolders.filter { $0.trashRootID == $0.id }
    }

    var trashRootPrompts: [Prompt] {
        store.prompts.filter { $0.deletedAt != nil && $0.trashFolderID == nil }
    }

    var trashItemCount: Int {
        store.trashedFolders.count + store.prompts.filter { $0.deletedAt != nil }.count
    }

    var trashRootCount: Int {
        trashRootFolders.count + trashRootPrompts.count
    }

    func trashChildFolders(of folderID: Int) -> [Folder] {
        store.trashedFolders.filter { $0.parentID == folderID }
    }

    func trashedPrompts(in folderID: Int) -> [Prompt] {
        store.prompts.filter { $0.deletedAt != nil && $0.folderID == folderID }
    }

    func restoreTrashedFolder(_ folder: Folder) {
        perform { try store.restoreFolder(folder.id) }
    }

    func purgeTrashedFolder(_ folder: Folder) {
        perform { try store.purgeFolder(folder.id) }
        if let id = promptID, !store.prompts.contains(where: { $0.id == id }) { promptID = nil }
        confirmPurgeFolderID = nil
    }

    func purgeAllTrash() {
        let selectedWasTrashed = selectedPrompt?.deletedAt != nil
        perform { try store.purgeAllTrash() }
        if selectedWasTrashed { promptID = nil }
        trashExpanded = false
        confirmPurgeAllTrash = false
    }

    // MARK: - 资源管理器

    func selectFolder(_ id: Int) {
        folderID = id
        toggleFolder(id)
    }

    func toggleFolder(_ id: Int) {
        if expandedFolders.contains(id) { expandedFolders.remove(id) }
        else { expandedFolders.insert(id) }
    }

    func beginNewFolder() {
        folderName = ""
        sheet = .newFolder
    }

    func beginRenameFolder(_ id: Int) {
        folderID = id
        folderName = store.folders.first { $0.id == id }?.name ?? ""
        sheet = .renameFolder
    }

    func requestDeleteFolder(_ id: Int) {
        folderID = id
        confirmDeleteFolder = true
    }
}

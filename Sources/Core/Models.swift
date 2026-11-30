import Foundation

struct Folder: Identifiable, Hashable {
    let id: Int
    let parentID: Int?
    let name: String
    let deletedAt: Date?
    let trashRootID: Int?

    var isTrashed: Bool { deletedAt != nil }
}

/// 一条提示词的工作副本。草稿内容与版本指针都挂在这里。
struct Prompt: Identifiable, Hashable {
    let id: Int
    let folderID: Int?
    let title: String
    let body: String
    let tags: String
    let version: Int
    let updatedAt: Date
    let branchID: Int?
    let baseID: Int?
    let deletedAt: Date?
    let placeholderStyles: [PlaceholderStyle]
    /// 非空表示这条提示词是随文件夹一起进入垃圾桶的，值是那次删除的根文件夹 ID。
    let trashFolderID: Int?
    let summary: String
    let author: String
}

/// 正文里 `【标签】` 的颜色样式。位置与长度使用 UTF-16 偏移，与 NSTextView 保持一致。
struct PlaceholderStyle: Codable, Hashable {
    let location: Int
    let length: Int
    let color: String
}

extension Array where Element == PlaceholderStyle {
    var jsonString: String {
        guard let data = try? JSONEncoder().encode(self) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}

func decodePlaceholderStyles(_ value: String) -> [PlaceholderStyle] {
    (try? JSONDecoder().decode([PlaceholderStyle].self, from: Data(value.utf8))) ?? []
}

/// 不可变的版本快照。
struct Revision: Identifiable, Hashable {
    let id: Int
    let promptID: Int
    let number: Int
    let title: String
    let body: String
    let tags: String
    let createdAt: Date
    let parentID: Int?
    let branchID: Int?
    let versionName: String
    let note: String
    let summary: String
    let details: String
    let archived: Bool
    let placeholderStyles: [PlaceholderStyle]
    /// 上锁的版本是只读的：不能改名、分支、合并、归档或作为工作起点。
    let locked: Bool
    /// 非空表示这个节点是合并结果，值是被并入的支线节点 ID；虚线从这里指向本节点。
    let mergedFromID: Int?
    /// 新建分支后立即生成的未提交节点。虚节点不进入正式历史，提交后才变实。
    let pending: Bool
}

struct PromptBranch: Identifiable, Hashable {
    let id: Int
    let promptID: Int
    let name: String
    let tipID: Int?
    let originID: Int?
}

/// 被折叠（打包）的连续版本区间。
struct FoldGroup: Identifiable, Hashable {
    let id: Int
    let promptID: Int
    let branchID: Int
    let firstID: Int
    let lastID: Int
    let count: Int
}

enum StoreError: LocalizedError {
    case sqlite(String)
    case invalidInput(String)

    var errorDescription: String? {
        switch self {
        case .sqlite(let message), .invalidInput(let message): message
        }
    }
}

enum TagText {
    static func list(_ value: String) -> [String] {
        value.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func normalized(_ value: String) -> String {
        list(value).joined(separator: ", ")
    }
}
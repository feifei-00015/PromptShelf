import Foundation

struct PromptExportResult {
    let promptCount: Int
    let folderCount: Int
    let files: [URL]
}

/// 把当前提示词导出成可读的 Markdown 文件，目录层级与软件里的文件夹一致。
/// 只导出未删除的提示词；版本历史仍在 SQLite 中，不写进导出文件。
enum PromptExporter {
    private static let reservedNames: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    ]

    static func export(folders: [Folder], prompts: [Prompt], to destination: URL) throws -> PromptExportResult {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)

        let paths = folderPaths(folders)
        for path in Set(paths.values) {
            let directory = destination.appendingPathComponent(path, isDirectory: true)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        var usedPaths: Set<String> = []
        var files: [URL] = []
        for prompt in prompts.filter({ $0.deletedAt == nil }).sorted(by: { $0.id < $1.id }) {
            let relativeDirectory = prompt.folderID.flatMap { paths[$0] } ?? ""
            let directory = relativeDirectory.isEmpty
                ? destination
                : destination.appendingPathComponent(relativeDirectory, isDirectory: true)
            let filename = uniqueFilename(for: prompt, in: relativeDirectory, used: &usedPaths)
            let url = directory.appendingPathComponent(filename)
            try Data(markdown(for: prompt, folderPath: relativeDirectory).utf8)
                .write(to: url, options: .atomic)
            files.append(url)
        }

        return PromptExportResult(promptCount: files.count, folderCount: paths.count, files: files)
    }

    // MARK: - 文件内容

    private static func markdown(for prompt: Prompt, folderPath: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let tags = TagText.list(prompt.tags).map(yamlString).joined(separator: ", ")
        var lines = [
            "---",
            "id: \(prompt.id)",
            "title: \(yamlString(prompt.title))",
            "folder: \(yamlString(folderPath))",
            "tags: [\(tags)]",
            "summary: \(yamlString(prompt.summary))",
            "author: \(yamlString(prompt.author))",
            "version: \(prompt.version)",
            "updated: \(formatter.string(from: prompt.updatedAt))",
            "---",
            "",
        ]
        let body = prompt.body
        lines.append(body)
        if !body.hasSuffix("\n") { lines.append("") }
        return lines.joined(separator: "\n")
    }

    private static func yamlString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    }

    // MARK: - 目录与文件名

    private static func folderPaths(_ folders: [Folder]) -> [Int: String] {
        let byID = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        let siblings = Dictionary(grouping: folders, by: { $0.parentID })
        var leafNames: [Int: String] = [:]

        for group in siblings.values {
            let bases = group.map { sanitize($0.name, fallback: "未命名文件夹") }
            // APFS 默认大小写不敏感：`Work` 和 `work` 是同一个目录，必须按小写判重。
            let keys = bases.map { $0.lowercased() }
            let counts = Dictionary(grouping: keys, by: { $0 }).mapValues(\.count)
            for (index, folder) in group.enumerated() {
                let base = bases[index]
                leafNames[folder.id] = counts[keys[index], default: 0] > 1
                    ? "\(base) (\(folder.id))"
                    : base
            }
        }

        var result: [Int: String] = [:]
        for folder in folders {
            var components: [String] = []
            var current: Folder? = folder
            var seen: Set<Int> = []
            while let node = current, seen.insert(node.id).inserted {
                components.append(leafNames[node.id] ?? sanitize(node.name, fallback: "未命名文件夹"))
                current = node.parentID.flatMap { byID[$0] }
            }
            result[folder.id] = components.reversed().joined(separator: "/")
        }
        return result
    }

    private static func uniqueFilename(for prompt: Prompt, in directory: String,
                                       used: inout Set<String>) -> String {
        let base = sanitize(prompt.title, fallback: "未命名提示词")
        // APFS 默认大小写不敏感：`Test.md` 和 `test.md` 是同一个文件，键必须小写。
        func key(_ name: String) -> String { (directory + "/" + name).lowercased() }

        var candidate = "\(base).md"
        if used.insert(key(candidate)).inserted { return candidate }

        candidate = "\(base) (\(prompt.id)).md"
        if used.insert(key(candidate)).inserted { return candidate }

        var suffix = 2
        while !used.insert(key(candidate)).inserted {
            candidate = "\(base) (\(prompt.id)-\(suffix)).md"
            suffix += 1
        }
        return candidate
    }

    private static func sanitize(_ value: String, fallback: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|")
            .union(.newlines)
            .union(.controlCharacters)
        var cleaned = value.components(separatedBy: forbidden).joined(separator: "-")
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        // APFS 文件名上限是 255 字节；中文按 UTF-8 可能占 3 字节，不能按字符数截断。
        while cleaned.utf8.count > 180, !cleaned.isEmpty { cleaned.removeLast() }
        if cleaned.isEmpty { cleaned = fallback }
        if reservedNames.contains(cleaned.uppercased()) { cleaned = "_" + cleaned }
        return cleaned
    }
}

import Foundation

// Cross-platform check helper. Compiled against macos/Sources/Core so it exercises the
// real macOS repository code, not a second implementation.

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    fputs("usage: macos-check <prompts.sqlite> read|commit|json\n", stderr)
    exit(2)
}
let path = arguments[1]
let mode = arguments[2]
let store = try LibraryStore(databaseURL: URL(fileURLWithPath: path))
print("MAC prompts", store.prompts.count, "folders", store.folders.count)

func integrity() throws {
    let value = try store.database.query("PRAGMA integrity_check") { $0.text(0) }.first ?? "?"
    print("MAC integrity", value)
    let foreignKeys = try store.database.query("PRAGMA foreign_key_check") { $0.int(0) }.count
    print("MAC foreign_key_check", foreignKeys)
}

try integrity()

switch mode {
case "commit":
    guard let weekly = store.prompts.first(where: { $0.title == "周报生成" }) else {
        fputs("weekly prompt missing\n", stderr)
        exit(1)
    }
    try store.loadRevisions(for: weekly.id)
    try store.saveDraft(promptID: weekly.id, title: weekly.title,
                        body: weekly.body + "\nMac 追加一行。", tags: weekly.tags)
    let id = try store.commit(promptID: weekly.id, versionName: "Mac 验证",
                              summary: "跨端验证", details: "Swift 写入")
    print("MAC committed", id)
    try store.loadRevisions(for: weekly.id)
    print("MAC revisions", store.revisions.count)
case "json":
    let board = try store.loadWorkbench()
    print("MAC workbench_cards", board.cards.count, "groups", board.groupIDs.count)
    for card in board.cards {
        print("MAC card", card.name, card.styles.count, card.groupID?.uuidString ?? "-")
    }
    let ball = try store.loadQuickBall()
    print("MAC quickball_slots", ball.assignedCount, ball.hotkey.displayString)
    if let styled = store.prompts.first(where: { $0.title == "跨端样式" }) {
        print("MAC styled_body", styled.body)
        print("MAC styled_styles", styled.placeholderStyles.map { "\($0.location)/\($0.length)/\($0.color)" })
        print("MAC styled_plain", PlaceholderSyntax.plainText(styled.body))
    }
default:
    for prompt in store.prompts {
        try store.loadRevisions(for: prompt.id)
        print("MAC prompt", prompt.id, prompt.title, "revs", store.revisions.count,
              "branches", store.branches.count, "folds", store.foldGroups.count,
              "base", prompt.baseID as Any)
    }
    if let weekly = store.prompts.first(where: { $0.title == "周报生成" }) {
        try store.loadRevisions(for: weekly.id)
        print("MAC latest", store.revisions.first?.versionName ?? "",
              store.revisions.first?.summary ?? "")
    }
}

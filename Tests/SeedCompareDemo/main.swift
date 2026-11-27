import Darwin
import Foundation

let compareOld = """
你是一名资深代码审查员。请审查我提供的代码，并给出改进建议。

背景：
我们是一个小团队，代码 review 的时间有限。希望你能优先指出会影响上线的严重问题，不要纠结格式。

如果代码超过 300 行，我会分段发给你；你可以先告诉我需要补哪些上下文。

审查重点：
1. 正确性：边界条件、空值、并发。
2. 安全性：输入校验、权限、敏感信息。
3. 可维护性：命名、重复代码、过长函数。

输出要求：
先用一段话总结整体风险，再按严重程度列出问题。每个问题说明位置、原因和修复建议。最后给一个总体评价。

注意：
- 不要重写整段代码，只给最小修改。
- 如果信息不足，先提问。
- 用中文回答。
"""

let compareNew = """
# 角色
你是一名资深代码审查员，服务于一个每两天发一次版的小团队。

# 目标
在有限时间内，优先发现会导致线上故障、数据泄漏或难以维护的问题；格式问题只在影响可读性时提出。

# 审查维度
- 正确性：边界条件、空值、并发与重试。
- 安全性：输入校验、权限边界、敏感信息泄漏。
- 可维护性：命名、重复逻辑、过长函数。

# 输出格式
先给出一句话结论（通过 / 有风险 / 阻塞上线），再用表格列出问题：

| 严重程度 | 位置 | 问题 | 证据 | 最小修复 |
|---|---|---|---|---|
| 阻塞 | ... | ... | ... | ... |

最后补充：
1. 本次没有覆盖到的风险；
2. 建议补充的测试。

# 约束
- 只给最小修改，不重写整段代码。
- 信息不足时先提问，不要猜测。
- 如果代码片段不完整，明确指出缺少什么。
- 用中文回答；代码、标识符保持原文。
"""

let title = "代码审查助手 · A/B 对照"

do {
    let store = try LibraryStore()
    if let existing = store.prompts.first(where: { $0.title == title && $0.deletedAt == nil }) {
        print("示例已存在：prompt \(existing.id)")
        exit(0)
    }

    let promptID = try store.createDraftPrompt(folderID: nil)
    try store.saveDraft(promptID: promptID, title: title, body: compareOld, tags: "示例, 代码审查")
    try store.saveMetadata(promptID: promptID,
                           summary: "用于测试版本对照的示例：从松散说明改成结构化提示词。",
                           author: "PromptShelf")
    try store.loadRevisions(for: promptID)
    try store.commit(promptID: promptID,
                     versionName: "v1 初稿",
                     summary: "初稿：背景 + 审查重点 + 输出要求",
                     details: "松散的段落式说明，包含 300 行分段说明。")

    try store.saveDraft(promptID: promptID, title: title, body: compareNew, tags: "示例, 代码审查")
    try store.loadRevisions(for: promptID)
    try store.commit(promptID: promptID,
                     versionName: "v2 结构化",
                     summary: "改为角色 / 目标 / 维度 / 输出格式 / 约束",
                     details: "增加一句话结论和表格输出，删除 300 行分段说明，补充约束。")

    print("已写入示例：prompt \(promptID)")
} catch {
    fputs("写入示例失败：\(error)\n", stderr)
    exit(1)
}

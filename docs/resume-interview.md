# PromptShelf 项目介绍与面试准备

以下内容依据 2026-11-30 的本地工作区整理。Windows 客户端代码当前还未提交，跨端数据往返脚本已在 macOS 上通过，Windows 实机交互仍待验证。

## 简历版

**项目名称**  PromptShelf｜跨平台提示词管理器

**技术栈**  Swift、SwiftUI、AppKit、SQLite3、Go、Wails v3、TypeScript、Vite、WebView2

**项目简介**  面向需要反复编写和复用提示词的用户，提供分层管理、版本分支、正文差异对照、占位符、模块化拼接和快捷调用。数据保存在本地 SQLite，macOS 客户端采用 SwiftUI 与 AppKit，Windows 客户端采用 Go 与 Wails。

**主要工作**

1. 设计提示词的草稿、不可变版本快照与分支关系。通过版本父节点、分支末端和当前工作起点记录演化路径，实现从历史版本建分支、虚节点暂存、提交、折叠与锁定，并用 SQLite 事务维护提交和分支更新的一致性。
2. 实现面向提示词的正文差异算法。先按标题、列表、表格、代码和自然句切分，再进行行级序列对齐与字符级高亮。长文本使用唯一行锚点缩小对齐范围，避免大规模动态规划造成界面卡顿。
3. 设计 `【名称（cN）】` 占位符语法与工作台模块拼接。维护占位符颜色、原文位置和 UTF-16 范围，支持同名占位符批量替换、实时预览、复制纯文本及保存为新提示词；工作台编辑独立副本，保留原提示词内容。
4. 构建 Swift 与 Go 共用的 SQLite v11 数据结构，并编写跨端往返验证脚本，检查版本历史、工作台编组、快捷球配置和占位符样式在两端连续读写后的完整性。

## 技术亮点与面试追问

### 1. 草稿、版本和分支如何区分？

草稿保存在 `prompts` 的工作区字段，日常保存不会新增版本。提交才会把标题、正文、标签、占位符样式、说明和父节点写成 `revisions` 快照，并更新分支末端与工作起点。从旧节点继续修改时，提交逻辑会生成新分支。显式新建分支时，会先复制来源内容生成一个 `pending` 虚节点，提交再将它固化。版本号由 `next_number` 分配，历史删除造成编号空洞时也能继续递增。[源码：LibraryStore.swift](../Sources/Core/LibraryStore.swift) · [源码：Schema.swift](../Sources/Core/Schema.swift)

### 2. 为什么版本操作要放进事务？合并到底做了什么？

一次提交同时涉及新增版本、更新分支末端和修改当前工作起点。`Database.transaction` 使用 `BEGIN IMMEDIATE`，出错后回滚，避免只有一部分状态写入。分支合并会把所选来源版本的内容复制成目标分支末端的新版本，记录 `merged_from_id` 供界面画出来源关系。它没有逐行处理内容冲突，面试时应准确说明这一点。[源码：Database.swift](../Sources/Core/Database.swift) · [源码：LibraryStore.swift](../Sources/Core/LibraryStore.swift)

### 3. 提示词对照怎样兼顾中文和长文本？

`TextSegmentation` 将自然段按句末标点拆分，把标题、列表、表格和代码作为独立单元，并避免在占位符、行内代码和 URL 内部断开。`TextDiff` 对较短文本使用行级动态规划，再用字符级最长公共子序列标出具体变化。当两边行数乘积超过 40,000 时，先查找两边都唯一出现的相同行，取顺序一致的锚点，把对照拆成更小区段；过大的残余区段按位置配对。字符级对照也设置了规模上限。[源码：TextSegmentation.swift](../Sources/Core/TextSegmentation.swift) · [源码：TextDiff.swift](../Sources/Core/TextDiff.swift)

### 4. 为什么占位符位置使用 UTF-16？

macOS 的 `NSRange` 与 `NSString` 按 UTF-16 代码单元定位。包含 emoji 的文本中，UTF-8 字节偏移、Swift 的字符下标和 UTF-16 偏移可能不同。预览会先扫描原文 token，在替换后重新计算每个占位符在拼接结果中的 `NSRange`；Windows Go 实现也提供 UTF-16 长度与切片换算，保证跨端存储的样式范围一致。跨端脚本用带 emoji 的占位符样例验证这一点。[源码：WorkbenchPreview.swift](../Sources/Core/WorkbenchPreview.swift) · [源码：Go workbenchpreview.go](../windows/internal/domain/workbenchpreview.go) · [验证脚本](../windows/scripts/cross-check-macos.sh)

### 5. 工作台为什么编辑副本？

从资源管理器拖入提示词时，工作台复制正文、样式和来源 ID 到一张卡片。后续拖动、编组和修改只改变工作台状态，用户可以自由组合多个模块，再决定是否将成品另存为提示词。卡片使用扁平数组保持顺序，同组卡片共享 `groupID`；读取旧版 `entries` 结构时会转换成当前模型。[源码：WorkbenchModel.swift](../Sources/Core/WorkbenchModel.swift) · [源码：WorkbenchPreview.swift](../Sources/Core/WorkbenchPreview.swift)

### 6. 跨平台共用数据库如何验证？

Windows 版用 Go 实现存储和业务规则，macOS 版用 Swift 实现，两端遵守同一个 SQLite v11 结构。往返脚本依次让 Go 建库、Swift 提交、Go 再提交、Swift 读取，然后检查 `integrity_check`、`foreign_key_check`、版本数量及工作台、快捷球、占位符 JSON。2026-11-30 本机运行结果为 `cross-platform check passed`。这一结果覆盖了脚本中的数据路径，Windows 图形界面的实际交互仍需要 Windows 设备验证。[验证脚本](../windows/scripts/cross-check-macos.sh) · [Windows 说明](../windows/README.md)

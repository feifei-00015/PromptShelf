# PromptShelf 项目简述

PromptShelf 是一款面向 macOS 的轻量级提示词管理器。它把常用提示词整理在文件夹中，并提供可回溯的版本历史和用于拼接提示词的工作台。当前数据保存在本机，复制提示词后由用户粘贴到目标应用。

## 技术栈

- **界面：**SwiftUI；正文与彩色占位符编辑使用 AppKit 的 `NSTextView`。
- **数据：**系统 SQLite3。提示词、草稿、版本关系、文件夹和工作台状态保存在 `~/Library/Application Support/PromptShelf/prompts.sqlite`。
- **平台与构建：**macOS 14 及以上；使用 Swift 编写，通过 `scripts/build-app.sh` 编译原生 `.app`，无第三方运行时依赖。
- **验证：**`scripts/test.sh` 先编译 `Sources/Core` 并运行临时 SQLite 数据库测试（含纯规则），再编译 UI 层运行视图模型交互测试；两步都不渲染界面，也不访问真实数据库。

## 希望实验的效果

1. **快速复用：**按文件夹和标签找到提示词，一键复制；用 `【网页网址】` 等彩色占位符标明后续需要填写的位置。
2. **安全试改：**编辑内容先保存为草稿，正式提交才进入版本树；可以从旧节点分支、回到旧版、折叠中间节点，并保留可恢复的灰色节点。
3. **模块化组合：**把协作风格、代码要求和具体任务等模板放入工作台的独立模块。按顺序拼接后，在组合结果中临时修改各模块，原模板不随之改变。组合内容可以整体复制，也可以另存为新的提示词草稿。
4. **低资源占用：**利用 macOS 原生界面和系统数据库，避免引入浏览器运行时。应用体积、内存和耗电仍需实际测量，当前没有性能基准结果。

## 当前已具备

- 资源管理器式多级文件夹（文件夹内可再建文件夹或提示词），提示词以标题挂在所属文件夹下；顶部搜索与三个图标按钮、空白处和文件夹的右键菜单；搜索与剪贴板复制。
- 鼠标悬停在提示词上会在右侧弹出只读预览，显示标签、简介与作者。
- 提示词与文件夹都可通过拖动改变位置：拖入文件夹、拖回根目录，文件夹之间不能形成循环。
- 垃圾桶固定在左栏底部：删除文件夹会把整棵文件夹和提示词一起移入；垃圾桶按原层级展示，恢复文件夹时整体还原，恢复单个提示词回到原文件夹，右键可清空。打开标签筛选面板时垃圾桶被顶到面板上方。
- 标签筛选面板：在左栏底部展开、可上下拖动调整高度；按提示词标签汇总并赋予固定颜色，未选中半透明、选中实色，支持多选筛选与一键清除。垃圾箱与标签面板的高度会相互让位，展开后仍为提示词树保留最小空间。
- 左侧资源管理器、编辑区、右侧版本树三块区域可拖动边界调整宽度；工作台的来源/组合结果两栏也可拖动。分栏宽度与标签面板高度会记住。
- 草稿保存、正式提交、分支、回退、版本树、折叠组与灰色节点。
- 带颜色的占位符：直接在正文输入 `【名称】` 或 `【名称（cN）】`，序号对应全局调色板（默认七色彩虹、最多 20 色）；平时隐藏 `（cN）`，光标进入时显示并可直接改序号换色；跨行书写时按整行代码块样式渲染。占位符设置只负责颜色与预览，调色板颜色可单独修改并全局生效。
- 提示词标签以彩色胶囊编辑（矩形 + 右侧尖角、颜色按名称自动分配），支持添加/移除；简介与作者作为提示词元数据自动保存。编辑器默认只显示标题与正文，标签/简介/作者由操作按钮下方的图标按钮展开。
- 本地工作台：空模块、提示词导入、模块排序与单层分组、独立编辑、清空与结构撤销、自动保存、复制组合结果和另存新草稿。资源管理器中的提示词可以直接拖入工作台，右键菜单也提供“加入第一个空模块”。

## 代码结构

```
Sources/
  Core/                      不依赖 SwiftUI / AppKit
    Models.swift             文件夹、提示词、版本、分支、折叠组、占位符样式
    VersionRules.swift       版本操作资格（纯函数，输入 VersionGraph）
    WorkbenchModel.swift     工作台状态与组合/移动/分组规则
    Database.swift           SQLite 连接、语句准备、事务
    Schema.swift             建表、v2–v7 迁移、升级前一致性备份
    PromptRepository.swift   全部 SQL 与行映射
    LibraryStore.swift       应用操作与可观察的持久数据
  UI/
    PromptShelfApp.swift     @main、启动失败页
    LibraryViewModel.swift   界面状态与操作编排
      +Explorer.swift        资源管理器、垃圾桶、文件夹/提示词移动
      +Placeholder.swift     全局占位符调色板
    LibraryView.swift        窗口布局、分栏与确认对话框
    ExplorerPane.swift       资源管理器外壳：顶部栏、标签筛选、垃圾桶
    ExplorerRows.swift       文件夹/提示词/垃圾桶行与拖动预览
    PromptPreviewCard.swift  提示词悬停预览（标签、简介、作者）
    EditorPane.swift  HistoryPane.swift
    Theme.swift              颜色、标签配色、图标按钮样式
    LayoutControls.swift     分栏拖拽、流式布局、底部尺寸约束
    TagViews.swift           尖角标签胶囊
    PlaceholderSettingsView.swift  占位符颜色设置与预览
    PlaceholderEditor.swift  AppKit 正文编辑器；EditorIdentity 区分提示词与模块
    VersionGraphView.swift   WorkbenchView.swift  Sheets.swift
    Components.swift         PaneHeader、ModePicker
Tests/main.swift             Core 行为测试 + 纯规则测试
Tests/ViewState/main.swift   视图模型交互测试（独立临时库，不渲染界面）
```

依赖方向：`UI → LibraryViewModel → LibraryStore → PromptRepository → Database`。`VersionRules` 与 `WorkbenchModel` 不引用存储或界面，返回明确的原因字符串或新状态，便于直接测试。

说明：

- `LibraryStore` 负责完整用户操作（保存草稿、提交与自动分叉、回退、折叠、灰色节点、垃圾桶、工作台读写），并把结果放入 `@Published` 数据；具体 SQL 全在 `PromptRepository`。
- `LibraryViewModel` 保存界面状态（当前提示词、预览版本、草稿文本、搜索、弹窗、布局、工作台选择）并编排用户操作，不写 SQL，也不做版本资格判断；资源管理器/垃圾桶与占位符调色板已拆到扩展文件。
- 编辑器身份从整数哈希改为 `EditorIdentity.prompt(Int)` / `.module(UUID)`，切换内容时不再受 `UUID.hashValue` 变化或碰撞影响。
- `PROMPTSHELF_DATABASE` 环境变量可指定数据库路径，仅用于隔离的构建冒烟测试；正常启动仍使用应用支持目录。

## 本轮重构的取舍

- **没有为持久化单独抽 protocol。**当前只有 SQLite 一种实现，测试使用真实临时数据库更接近生产行为；等出现第二种实现（例如云同步）再引入接口，避免只为一层注入增加空转。
- **没有把 Core 提成独立 Swift Package。**先用目录边界加编译范围形成约束：`scripts/test.sh` 只编译 `Sources/Core`，Core 中一旦出现 SwiftUI/AppKit 就会直接编译失败。规则稳定后再考虑建包。
- **应用操作与界面状态分成两层。**`LibraryStore` 管数据与操作，`LibraryViewModel` 管界面；没有让视图直接持有数据库或拼 SQL。
- **暂未标注 `@MainActor`。**应用仍是单窗口、主线程同步调用；现在直接标注会让 `App.init` 和命令行测试都要额外处理隔离。迁移 Swift 6 时再统一收紧，并在那时补上线程约束测试。
- **构建与测试脚本按目录取源文件。**`build-app.sh` 递归编译 `Sources`；`test.sh` 先只编译 `Sources/Core`，再由 `test-viewmodel.sh` 编译 UI 层运行交互测试，不再手工维护文件清单；模块缓存固定在工作区内，避免受系统临时目录权限影响。

## 尚未完成或验证

- **真实 Git 或 GitHub 同步：**目前是本地 Git 风格版本历史，没有远程上传、拉取、冲突处理或分支合并。
- **从版本树分离为新提示词：**界面保留入口，数据操作尚未实现。
- **原生鼠标拖放验收：**已接入资源管理器提示词拖动和工作台放置逻辑，但自动化工具未能完成实际拖动手势，仍需在 Mac 上人工确认拖入、重排及分组交互。右键菜单的“加入第一个空模块”不依赖拖动手势，可直接使用。
- **界面人工验收：**重构后构建与 Core 测试通过，但选择、保存、提交、回退、占位符、垃圾桶、工作台另存等界面路径仍建议逐项点一遍。
- **性能测量与打包发布：**尚无应用体积、常驻内存、耗电的正式基准，也没有安装包或自动更新流程。

## 数据库兼容

表结构为 `PRAGMA user_version = 7`：v6 为文件夹增加 `deleted_at` / `trash_root_id`，为提示词增加 `trash_folder_id`；v7 为提示词增加 `summary` 与 `author`。v6 及更早的数据库会在启动时自动迁移并保留升级前备份，WAL 行为不变。
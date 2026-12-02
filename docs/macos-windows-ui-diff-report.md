# PromptShelf macOS 与 Go/Wails 版界面及交互差异报告

> 核对日期：2026-12-01。以当前工作区源码为准：macOS 为 `Sources/UI`、`Sources/Core`，跨平台版为 `windows/frontend/src`、`windows/internal`。本报告只要求按钮区域和交互语义对齐，不要求像素、图标、动画或控件外观相同。

## 结论

两端的主框架都是「左侧资源管理器—中间编辑器—右侧功能区」，主要功能也均有对应实现。但按钮的**所在区域、顺序和显隐**尚未对齐；有一处可从源码确定的状态行为不同：新建提示词会在 Go/Wails 版清除标签筛选，在 macOS 版不会。独立窗口、工作台预览和存储位置切换也采用不同操作流程。现有 `windows/README.md` 和 `windows/docs/implementation-notes.md` 将若干差异记录为有意设计；若当前目标改为按钮位置和交互一致，应以本报告列出的待调整项重新验收。

## 建议先处理的差异

| 优先级 | 位置 / 场景 | macOS 当前行为 | Go/Wails 当前行为 | 建议验收标准 | 源码证据 |
| --- | --- | --- | --- | --- | --- |
| P1 | 左栏顶部“设置” | 搜索框下一行与新建提示词、新建文件夹、标签筛选同排，靠右 | 搜索框上方另有品牌栏，“设置”在品牌栏右端 | 将四个按钮放在搜索框下同一行，顺序一致；品牌元素可另行设计 | [Mac](../Sources/UI/ExplorerPane.swift#L39-L61) · [Go 前端](../windows/frontend/src/explorer.ts#L30-L63) |
| P1 | 左栏底部标签 / 垃圾桶 | 树下方先是可展开的垃圾桶列表，再是垃圾桶入口；打开标签面板时标签在垃圾桶入口**下方** | 标签面板在垃圾桶入口**上方**；展开的垃圾桶列表在入口**下方** | 统一为 Mac 的垂直次序，并检查展开后滚动与面板高度 | [Mac](../Sources/UI/ExplorerPane.swift#L16-L31) · [Go 前端](../windows/frontend/src/explorer.ts#L94-L99) |
| P1 | 新建提示词时的标签筛选 | 清空搜索词，保留 `selectedTags`，并打开新提示词 | 同时清空搜索词和 `selectedTags` | 选中标签后点击“新建提示词”，两端标签选中状态及过滤结果一致；需产品决定是否保留 Mac 现状 | [Mac](../Sources/UI/LibraryViewModel.swift#L577-L591) · [Go 前端](../windows/frontend/src/state.ts#L431-L440) |
| P1 | 工作台顶部 / 底部操作 | 顶部从左到右为“生成预览”、数量、“新建空模块”、撤销、“更多”（含复制纯文本、另存、全部展开/收起）、清空 | 顶部从左到右为“空模块”、“从提示词”、数量、撤销、全部展开、全部收起、预览、清空；底部另有“复制全部”“另存为提示词” | 保留 Go 端可用功能，但把同名核心操作放回 Mac 的区域和顺序；额外的“从提示词”入口单独安排 | [Mac](../Sources/UI/WorkbenchView.swift#L52-L113) · [Go 前端](../windows/frontend/src/workbench.ts#L18-L93) |
| P1 | 右侧功能区折叠栏 | 展开按钮在最上面，分隔线后依次为版本树、工作台、快捷球 | 三个功能按钮在最上面，展开按钮在最下面 | 统一展开按钮与功能按钮的上下次序 | [Mac](../Sources/UI/FunctionPanel.swift#L175-L215) · [Go 前端](../windows/frontend/src/panels.ts#L30-L49) |
| P1 | 编辑器“占位符设置” | 编辑器底部左侧，和暂存状态同一栏 | 标题下方的元数据工具行右端 | 将入口放在同一相对区域；确认打开后的设置内容和关闭方式 | [Mac](../Sources/UI/EditorPane.swift#L411-L430) · [Go 前端](../windows/frontend/src/editor.ts#L235-L242) |
| P2 | 版本树“回到主线” | 整个主窗口右下角的浮动按钮，仅在版本树展开且有主线末节点时显示 | 版本树内部顶部工具栏的固定按钮 | 位置及出现条件与 Mac 对齐；至少不要在无主线末节点时提供无效按钮 | [Mac](../Sources/UI/LibraryView.swift#L29-L49) · [Go 前端](../windows/frontend/src/graph.ts#L614-L650) |
| P2 | 编辑器暂存 / 提交 | 顶部右侧各一个按钮；底部只放占位符设置和状态 | 顶部右侧图标各一个，底部又有带文字的暂存、提交按钮 | 核心操作保持单一主入口，避免同一窗格出现两套操作位置 | [Mac](../Sources/UI/EditorPane.swift#L138-L167) · [Go 前端](../windows/frontend/src/editor.ts#L140-L171) [底部](../windows/frontend/src/editor.ts#L308-L343) |
| P2 | 快捷球设置 | 启用开关 → 快捷键 → 十个竖排栏位 → 使用说明；快捷键按钮旁是恢复默认图标 | 同样的段落顺序，但十个栏位用网格，恢复默认为文字按钮，缺少底部的完整操作说明 | 若要求按钮位置接近，栏位改为逐行排列，恢复默认紧邻快捷键；补齐键盘和关闭说明 | [Mac](../Sources/UI/QuickBallView.swift#L49-L56) [栏位](../Sources/UI/QuickBallView.swift#L144-L172) · [Go 前端](../windows/frontend/src/quickball.ts#L188-L255) |

## 操作流程不同，需要明确产品取舍

1. **功能区独立窗口**：Mac 从功能标签拖出成为独立窗口；Go/Wails 在功能区标题栏提供“打开独立窗口”按钮，并在右栏出现“嵌回右侧”。结果类似，但鼠标操作和入口不同。若“交互逻辑一样”包含拖拽，需增加同样的拖出与嵌回手势；否则应把显式按钮视为跨平台约定并在两端统一。[Mac](../Sources/UI/FunctionPanel.swift#L132-L156) · [Go 前端](../windows/frontend/src/panels.ts#L52-L99)
2. **工作台预览**：Mac 调用独立预览窗口；Go/Wails 用当前窗口内的弹窗。预览、替换、复制等操作应在运行时再逐项核对窗口焦点与关闭后返回位置。[Mac](../Sources/UI/WorkbenchView.swift#L52-L59) · [Go 前端](../windows/frontend/src/workbench.ts#L627) · [既有实现说明](../windows/docs/implementation-notes.md#L89)
3. **数据存储位置切换**：Mac 选择新位置后提示退出重开生效；Go/Wails 立即切换并重置编辑会话。这是用户可观察的交互差异，也涉及尚未暂存的编辑内容和后续导航；建议明确两端统一的生效时点，再做流程验收。[Mac](../Sources/UI/Settings/SettingsView.swift#L140-L165) · [Go 前端](../windows/frontend/src/settings.ts#L117-L132) [会话重置](../windows/frontend/src/state.ts#L272-L290)
4. **左栏标签面板高度**：Mac 有拖动手柄；Go/Wails 仅固定自适应区域。若按钮位置对齐后还要求同样的展开空间控制，这项也需实现。[Mac](../Sources/UI/ExplorerPane.swift#L25-L30) · [Go 样式](../windows/frontend/src/styles.css#L264-L272)
5. **版本树控制密度**：Mac 主要通过节点右键菜单和多选后的操作条操作；Go/Wails 额外在顶部放“新建分支、折叠所选、展开折叠组、合并”，下方还有节点详情操作区。即使最终结果一致，按钮发现位置与可用状态仍不同。应以节点状态矩阵检查各入口是否禁用一致。[Mac](../Sources/UI/HistoryPane.swift#L75-L110) · [Go 前端](../windows/frontend/src/graph.ts#L614-L680)

## 已见一致之处与核对边界

- 三栏主结构、资源管理器顶部新建与标签按钮的相对先后、编辑器复制/暂存/提交、右侧三个功能页均有对应实现。[Mac 主布局](../Sources/UI/LibraryView.swift#L15-L27) · [Go 主布局](../windows/frontend/src/app.ts#L18-L27)
- 普通点击提示词使用当前窗格，拖到分隔条才拆新窗格；Go 的新建流程也会直接打开编辑器。这些是源码可核对的对齐点。[Mac](../Sources/UI/LibraryViewModel.swift#L203-L235) · [Go](../windows/frontend/src/state.ts#L427-L455)
- 本次是**静态源码检查**，没有在 Windows 实机运行，也没有以同一窗口尺寸做截图测量。因此不报告像素偏差、响应式挤压、系统级热键或焦点恢复为已验证缺陷。仓库现有的 Go 单元测试、前端自检和跨端数据库往返测试不能替代按钮位置的视觉验收。[现有验证记录](../windows/README.md#L203-L216)

## 建议验收顺序

1. 统一左栏顶部、底部顺序和右侧折叠栏 → 在相同窗口尺寸下截图，检查入口区域、顺序、显隐。
2. 统一编辑器与工作台按钮区域 → 用草稿、只读版本、垃圾桶、空工作台、有内容工作台逐状态检查。
3. 决定“新建后是否保留标签筛选”、独立窗口、预览、存储位置切换的统一语义 → 两端执行相同操作脚本，比较结果和返回位置。
4. 在 Windows 实机复验拖放、热键、独立窗口和焦点行为。

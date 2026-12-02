# PromptShelf Windows 版重构指南（Go + Wails）

> 用途：交给执行 Agent 的实施说明。目标是重做 Windows 客户端，保留 macOS 版的功能和数据语义；Windows 界面可以重新设计。本文不要求现在实现多端同步。

## 1. 目标与完成标准

- 目标平台：Windows 10 22H2 与 Windows 11，先交付 x64；ARM64 在 x64 版本验收后评估。
- 技术路线：Go 负责业务逻辑、SQLite 和系统操作；Wails v3 承载 TypeScript/CSS/SVG 界面，使用 Windows WebView2。不要把 Swift 代码、macOS 运行时或 Docker 放进客户端。
- 功能标准：以当前 macOS 版的操作结果为准，界面布局与动画可以不同；草稿、版本图、工作台、快捷球等功能不能因换技术栈而丢失。
- 数据标准：首版沿用 SQLite `user_version=11` 的逻辑结构。Windows 能无损打开 macOS 版生成的**一致性快照**；经 Windows 编辑后，macOS 版仍能打开并识别完整历史。
- 发布标准：提供可在 Windows 实机安装和运行的版本，记录安装包大小、首次启动时间及空闲/典型操作内存；没有实测前不声称具体体积或内存优势。
- 完成判据：本文第 7 节的功能、数据和发布验收全部通过。仅有可启动的 Wails 窗口不算完成。

### 当前项目的事实来源

- 功能说明：[README](../README.md)、[项目结构说明](project-overview.md)。
- 数据库表和迁移：[Schema.swift](../Sources/Core/Schema.swift)、[Database.swift](../Sources/Core/Database.swift)、[PromptRepository.swift](../Sources/Core/PromptRepository.swift)。
- 完整用户操作：[LibraryStore.swift](../Sources/Core/LibraryStore.swift)；版本操作资格：[VersionRules.swift](../Sources/Core/VersionRules.swift)。
- 可复用的行为样例：[Core 测试](../Tests/main.swift)、[界面状态测试](../Tests/ViewState/main.swift)。这里的“复用”指把相同输入与期望输出作为测试样例，Go 端仍需重新实现逻辑。

## 2. 技术边界与建议目录

把 Windows 工程放在仓库的 `windows/` 下，保留现有 macOS 源码与构建脚本。用 Wails v3 官方模板生成基础工程，再按模板实际目录组织，不为迎合下方示意目录重写生成工具。

```text
windows/
  go.mod                         固定 Go 模块及依赖版本
  internal/domain/               模型、版本规则、占位符、工作台规则
  internal/store/                SQLite 连接、迁移、SQL、快照
  internal/app/                  供 Wails 调用的用户操作
  internal/platform/             Windows 剪贴板、窗口、文件位置等少量适配
  frontend/                      TypeScript、CSS、SVG、静态资源
  testdata/                      无个人数据的 JSON 样例
  build/                         Wails 生成的构建配置；区分配置与产物
```

依赖方向：`frontend → Wails 调用边界 → app → domain/store`。SQLite 写入和版本规则放在 Go，不在 TypeScript 里各写一套。每个用户操作返回足够更新界面的状态；避免为单一 SQLite 实现增加抽象存储层。

首版采用 TypeScript、CSS、SVG 构建界面；优先使用 Wails 模板现有构建链。编辑器是唯一需要先做技术验证的控件：必须同时通过中文输入法、撤销、选区、emoji、占位符隐藏后缀及彩色显示的检查，再决定是否引入额外编辑器库。以数据库中的原始正文字符串为唯一内容来源，显示层不得悄悄改写 `【名称（cN）】`。

开发机准备 Go、Node.js/npm、Wails v3 和 Windows 构建工具；最终用户不需要这些开发工具。按 [Wails 安装说明](https://wails.io/quick-start/installation/)运行 `wails3 doctor`。在 Windows 实机或 Windows CI runner 上完成最终构建与验收，不能把 macOS 上的交叉编译成功当成 Windows 功能验证。选定可用的 Wails 稳定版本后固定版本和前端锁文件。

## 3. 数据兼容约束

### 3.1 沿用现有 SQLite

当前主表是 `folders`、`prompts`、`revisions`、`branches`、`fold_groups`；`workbench`、`quick_ball` 和 `meta` 也在数据库里。版本图由版本的父节点、分支、合并来源和折叠区间生成，不存成图片。以 [Schema.swift](../Sources/Core/Schema.swift) 的实际定义为准，不从界面截图反推字段。

- 默认数据库位置用 `%LOCALAPPDATA%\PromptShelf\prompts.sqlite`；设置中的自选存储目录须与 Mac 版同等可用。路径设置属于 Windows 本地偏好。
- 连接时启用 `PRAGMA foreign_keys=ON` 和 `PRAGMA journal_mode=WAL`。写操作沿用 Mac 版的事务边界；失败必须回滚。整型 ID 在 Go 中用 `int64`，经 Wails 传到 JavaScript 时避免超过安全整数范围，可在调用边界传十进制字符串。
- 时间字段是 SQLite `REAL`，含小数的 Unix **秒**，不是 JavaScript 毫秒；读取和写回不能抹掉精度。`NULL` 与 `0`、空字符串的含义不能混用。
- `draft_placeholder_styles`、`placeholder_styles`、`workbench.data`、`quick_ball.data` 保持 Mac 版 JSON 形状。工作台卡片的 UUID、顺序、`sourceID`、`groupID`、`collapsed` 等字段必须往返兼容；旧的 `entries` 格式按 [WorkbenchModel.swift](../Sources/Core/WorkbenchModel.swift) 兼容读取。
- `PlaceholderStyle.location/length` 是 **UTF-16 偏移**，Go 字符串切片是字节偏移。实现中必须显式转换，并用中文、emoji、换行组合测试。占位符语法与复制成纯文本的规则见 [Models.swift](../Sources/Core/Models.swift) 和 [PlaceholderSyntax.swift](../Sources/Core/PlaceholderSyntax.swift)。
- Windows 不能把 [QuickBallModel.swift](../Sources/Core/QuickBallModel.swift) 里的 macOS `keyCode` 当作 Windows 键码。快捷球栏位和启用状态可继续读写 `quick_ball.data`；Windows 热键单独存为本机偏好。更新栏位时保留原 JSON 中的 macOS 热键字段，保证 Mac 版再打开时热键不被破坏。
- 首版以 macOS `user_version=11` 为可直接导入的基线。若支持 v2–v10 旧库，应逐版移植 [Schema.swift](../Sources/Core/Schema.swift) 的迁移并测试；在实现前，对旧库明确提示先用 Mac 版升级，绝不能把旧库误当空库。遇到比客户端更新的 schema 版本应停止写入并提示升级客户端。
- 只在用户明确选择“导入并替换”且先生成备份后替换现有库；不要把导入误做成表级合并。Windows 与 Mac 各自使用本地副本，不同时打开网络共享上的同一个活动数据库文件。

SQLite 文件格式本身[跨平台](https://www.sqlite.org/onefile.html)。当前 Mac 版启用 WAL；运行中不能只复制主 `.sqlite` 文件。使用经过验证的在线备份方法，或 SQLite [`VACUUM INTO`](https://www.sqlite.org/lang_vacuum.html) 生成一致性快照；先写临时目标、校验成功后再替换正式文件。不要擅自删除正在使用的 `-wal` / `-shm` 文件。

SQLite Go 驱动先选一个并锁定版本，例如 [modernc.org/sqlite](https://pkg.go.dev/modernc.org/sqlite) 配合 `database/sql`。选择前做 v11 读写、事务、WAL、快照及 Windows x64 打包试验；若驱动显著影响体积或兼容性，记录实测数据再调整，不同时引入两套驱动。不要引入 ORM 重新解释现有 SQL。

### 3.2 同步只预留边界

当前 Windows 版应完全离线可用，不内置服务器、账户系统或 Docker。未来同步方案见 [多端同步草案](multi-device-sync-plan.md)：届时增加跨设备稳定 ID、变更追踪、删除标记和手动冲突选择，并让两端通过协议交换结构化数据。此次重构不提前改 v11 结构来猜测未来协议。工作台与快捷球是否同步尚未确定；语言、主题、窗口位置和 Windows 热键都保存在设备本地。

## 4. 功能移植清单

下表的“验收”是行为要求，不要求逐像素复制 macOS 界面。对照 [README](../README.md) 和源码确认细节；完成一组后再进入下一组。

| 模块 | 源码入口 | Windows 行为验收 |
| --- | --- | --- |
| 资源管理器 | [LibraryStore.swift](../Sources/Core/LibraryStore.swift)、[ExplorerPane.swift](../Sources/UI/ExplorerPane.swift) | 多级文件夹、搜索、标签筛选、预览、拖动移动；禁止文件夹移入自身后代。 |
| 草稿和编辑 | [EditorSession.swift](../Sources/UI/EditorSession.swift)、[PlaceholderEditor.swift](../Sources/UI/PlaceholderEditor.swift) | 保存草稿不生成版本；切换、关闭、退出时保存；未提交修改在切换工作起点前有提交/放弃/取消选择；占位符颜色、隐藏后缀、纯文本复制一致。 |
| 多窗格与功能区 | [MultiEditorView.swift](../Sources/UI/MultiEditorView.swift)、[DetachedFunctionWindows.swift](../Sources/UI/DetachedFunctionWindows.swift) | 并排编辑、各窗格独立状态、活动窗格决定版本树；版本树/工作台/快捷球可嵌入或独立窗口，关闭与隐藏的状态区别保留。 |
| 版本历史 | [VersionRules.swift](../Sources/Core/VersionRules.swift)、[VersionGraphView.swift](../Sources/UI/VersionGraphView.swift) | 提交完整快照；旧节点只读；从旧节点建分支及虚节点；暂存、提交、放弃；比较、折叠、灰化/恢复/删除、合并、上锁；父子及合并来源关系一致。 |
| 垃圾桶 | [LibraryStore.swift](../Sources/Core/LibraryStore.swift) | 提示词删除/恢复；整棵文件夹删除/恢复；单独恢复子项、清空垃圾桶后关系正确。 |
| 工作台 | [WorkbenchModel.swift](../Sources/Core/WorkbenchModel.swift)、[WorkbenchView.swift](../Sources/UI/WorkbenchView.swift) | 提示词导入为副本；卡片编辑不改原提示词；换序、编组、展开/收起、自动保存；拼接预览、占位符替换、复制和另存草稿。 |
| 快捷球 | [QuickBallController.swift](../Sources/UI/QuickBallController.swift)、[QuickBallModel.swift](../Sources/Core/QuickBallModel.swift) | 全局热键唤出；最多 10 个栏位；鼠标/键盘选择并复制；Esc、再次热键、点外部关闭；鼠标选择后焦点可回到原应用；被系统占用的热键有可见提示。 |
| 设置与导出 | [AppSettings.swift](../Sources/UI/Settings/AppSettings.swift)、[PromptExporter.swift](../Sources/Core/PromptExporter.swift) | 四种语言、主题、颜色；自选数据库目录；按文件夹导出 Markdown 到 Windows 下载目录，保留已有文件名清理和重名处理。 |

Windows 快捷键按平台习惯映射，例如保存用 `Ctrl+S`；不要把 Mac 的 `⌘`、Carbon 键码或窗口控制方式直接搬过来。快捷球以**复制到剪贴板**为完成动作，不模拟粘贴或申请额外输入权限。Wails v3 的[全局快捷键](https://wails.io/features/keyboard/global-shortcuts/)和[窗口选项](https://wails.io/features/windows/options/)可作为第一实现路径；焦点恢复、透明悬浮窗口和多显示器位置必须在 Windows 10/11 实机检查。

## 5. 实施顺序

1. **建立行为基线。** 运行现有 Mac 测试，整理不含用户真实内容的 v11 测试库和 JSON 样例；记录表结构、示例提示词的节点/分支/折叠/垃圾桶预期值。→ 验证：样例由 Mac 版打开，`PRAGMA integrity_check` 为 `ok`。
2. **起 Wails Windows 空壳。** 固定依赖与构建命令，配置 `%LOCALAPPDATA%` 数据位置、WebView2 缺失提示及基础窗口。→ 验证：Windows 10/11 x64 安装、启动、关闭、重开正常。
3. **先移植数据和纯规则。** 按 `Models → Database/Schema → PromptRepository → VersionRules/PlaceholderSyntax/TextDiff/WorkbenchModel → LibraryStore` 的依赖顺序实现。→ 验证：Go 测试使用临时库，通过 Mac 测试中的对应输入输出；Mac 快照在 Windows 读写后可由 Mac 再打开。
4. **做三个高风险界面原型。** 占位符编辑器、版本图、快捷球；先验证文本选区/输入法、节点操作、窗口焦点，再扩展整套界面。→ 验证：第 4 节对应行为在 Windows 实机可操作。
5. **补齐其余功能。** 资源管理器、多窗格、工作台、设置、导出、垃圾桶和本地化。→ 验证：第 4 节逐行通过，不能用“界面已显示”替代操作结果。
6. **打包与回归。** 使用 Wails 官方 [Windows 打包流程](https://wails.io/guides/build/windows/)生成安装包；安装包应处理少数缺失 WebView2 的 Windows 10 机器。[微软说明](https://learn.microsoft.com/en-us/microsoft-edge/webview2/concepts/distribution)指出 Windows 11 预装 WebView2，Windows 10 仍要检查边缘情况。→ 验证：干净 Windows 用户配置安装、卸载、重新安装后数据行为符合预期。

## 6. 轻量化约束

- 不引入 Electron、额外浏览器、常驻同步服务或前端大型组件库。Wails 使用系统 WebView2；前端资源随程序发布，不在运行时从 CDN 下载。
- 先做 x64，按需加载当前提示词的版本图与工作台内容；大型列表和多窗格应避免重复渲染。快捷球未唤出时不保留可见窗口。
- 把字体、图标、翻译、图片与可执行文件一起计入**安装包大小**；另外记录安装后磁盘占用与任务管理器中的应用及 WebView2 子进程内存。三者是不同指标。
- 不以 Wails 官方“典型约 10 MB”作为本项目承诺值；用项目自己的 Release 构建实测并在交付说明记录 Windows 版本、架构和测试数据量。
- 构建产物、`node_modules`、临时 SQLite 库和真实用户数据不能提交到 Git；源码、锁文件、必要的 Wails 构建配置和无个人信息的测试样例应提交。仓库当前 `.gitignore` 的 `build/` 会同时忽略 `windows/build/`，创建 Wails 工程时须调整规则，确保构建配置被跟踪、二进制产物仍被忽略。

## 7. 最终验收与交付物

**自动验证**

- Go 测试覆盖版本资格、提交/分支/合并/锁定/灰化、文件夹垃圾桶、占位符、工作台、导出和旧库读取；前端测试覆盖输入法及交互状态中可自动验证的部分。优先移植 [现有测试](../Tests/main.swift) 的边界场景，而非只测新代码的表面结果。
- 数据库双向核对：Mac v11 快照 → Windows 编辑 → Mac 打开。比较 `folders`、`prompts`、`revisions`、`branches`、`fold_groups` 的逻辑内容以及 `workbench`/`quick_ball` JSON 语义；`PRAGMA integrity_check=ok`，`PRAGMA foreign_key_check` 无结果。测试必须使用副本，不能操作用户真实库。
- 特殊样例包含：emoji 前后的 UTF-16 样式偏移、带小数 Unix 秒、旧版工作台 JSON、含虚节点和合并线的版本图、整棵文件夹垃圾桶、冲突的全局快捷键、Windows 不可用文件名。

**人工验证**

- Windows 10 22H2 与 Windows 11 各至少一台或对应测试环境；验证中文输入法、多显示器/DPI、拖拽、剪贴板、全局快捷键、窗口焦点、关闭/重开数据恢复。
- 记录安装包字节数、安装后磁盘占用、首次启动时间、空闲内存和打开大型版本图时的内存；若某项明显偏大，先定位资源或渲染原因，再决定是否更换依赖。

**交付**

- `windows/` 源码、依赖锁文件、构建/测试命令、安装包及对应版本号；附一份功能清单，逐项标明通过的测试和仍存在的限制。
- 更新仓库 README 的 Windows 构建和下载说明、CHANGELOG；不要改写 macOS 版既有功能描述。

## 8. 执行 Agent 的工作约束

以当前仓库的 Mac 行为和测试为准；碰到规则不明时先定位源码，再把假设写进变更说明。每个阶段做完就运行该阶段的验证，失败要修复后再推进。仅修改 Windows 重构所需文件及相应文档，不顺手重构 Swift 代码。不得用真实用户数据库作开发样例，也不得为了赶进度静默丢弃版本、垃圾桶或工作台数据。

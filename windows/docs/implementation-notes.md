# Windows 实现说明

本文记录 Go + Wails 重构时对 macOS 行为的对应关系、关键取舍和仍需在 Windows 实机
验证的点。功能验收要求见 [windows-go-wails-rebuild-guide.md](../../docs/windows-go-wails-rebuild-guide.md)，
构建与测试命令见 [../README.md](../README.md)。

## 1. 源码对应

| macOS（Sources/Core） | Windows（internal/） | 说明 |
| --- | --- | --- |
| `Models.swift` | `domain/models.go` | 结构体字段同名；ID 在 JSON 边界是十进制字符串 |
| `VersionRules.swift` | `domain/versionrules.go` | 纯函数，原因字符串保持一致 |
| `PlaceholderSyntax.swift` | `domain/placeholder.go` | 正则、`（cN）` 后缀、纯文本复制、颜色解析 |
| `TextSegmentation.swift` | `domain/textsegmentation.go` | 按换行/句号/标题/列表/表格/代码切行 |
| `TextDiff.swift` | `domain/textdiff.go` | 行相似度对齐、标题对、改写降级、字符级 LCS |
| `WorkbenchModel.swift` | `domain/workbench.go` | 扁平卡片、编组、换序、规范化；兼容旧 `entries` |
| `WorkbenchPreview.swift` | `domain/workbenchpreview.go` | 拼接、去后缀、替换、UTF-16 偏移 |
| `QuickBallModel.swift` | `domain/quickball.go` | 10 栏位、macOS 热键字段原样保留 |
| `PromptExporter.swift` | `domain/exporter.go` | 文件夹层级、大小写判重、Windows 保留名/非法字符 |
| `Database.swift` | `store/database.go` | 固定单连接、WAL、BEGIN IMMEDIATE、`VACUUM INTO` 快照 |
| `Schema.swift` | `store/schema.go` | v2–v11 迁移、升级前备份、旧版本号空洞处理 |
| `PromptRepository.swift` | `store/repository.go` | 全部 SQL 与行映射 |
| `LibraryStore.swift` | `store/store_ops.go` | 草稿、提交、分支、合并、折叠、垃圾桶 |
| `SeedData.swift` | `store/seed.go` | 首次启动的 15 版周报与两版风格示例 |
| `LibraryStore` + `EditorSession` | `app/*.go` | 绑定给前端的操作、偏好、窗口/剪贴板协调 |
| `LibraryViewModel` / SwiftUI | `frontend/src/*.ts` | 界面状态；版本资格仍调用 Go |

## 2. 关键实现细节

### 事务与单连接

macOS 版用一个 SQLite 连接，事务内继续调用 repository 方法。Go 的 `database/sql`
事务会占用连接，若在事务里再用连接池查询会死锁。`store.DB` 因此固定一个
`*sql.Conn`，自己执行 `BEGIN IMMEDIATE` / `COMMIT` / `ROLLBACK`，让事务内的
repository 调用共享同一连接，事务边界与 Swift 版一致。

### 快照

`VACUUM INTO` 写入目标同目录的临时文件，随后 `PRAGMA integrity_check`，再原子替换
目标并删除目标残留的 `-wal` / `-shm`。目标已存在时先改名为 `.old-*`，替换失败会
改回。存储位置切换、迁移前备份、导入前备份都走这一条路径。

### UTF-16

数据库里的 `PlaceholderStyle.location/length` 是 UTF-16 偏移；Go 字符串是 UTF-8
字节。`domain/text.go` 提供 `UTF16Len` / `ByteToUTF16` / `UTF16ToByte`，占位符解析
与样式平移全部先转 UTF-16。emoji（代理对）与中文都有测试。

### ID 与 JSON

Go 内 `int64`；对前端 DTO 使用 `json:",string"` 输出十进制字符串。工作台/快捷球
是 macOS 共享的 JSON，`sourceID` 与 `slots` 仍保持数字形状，以兼容 macOS 端。
Wails 绑定生成器把某些 `*int64` 生成为 `number|null`，与运行时字符串不一致；
`frontend/src/api.ts` 在唯一调用边界统一擦除生成类型，并使用 `frontend/src/types.ts`
作为权威类型。

### 快捷球热键

`quick_ball.data` 里的 `hotkey.keyCode/key/modifiers` 只属于 macOS。Windows 的
全局快捷键保存在 `%LOCALAPPDATA%\PromptShelf\preferences.json`；保存栏位时先读出
原 JSON，只修改 `enabled/slots` 再写回，macOS 热键字段不受影响。

### 版本树

分支决定 x 轨道、深度决定 y；折叠组只画代表节点，子节点连线沿 `parentID` 或
代表节点收敛；合并来源画虚线。资格判断（折叠、灰化、上锁、新建分支、合并、
移除）全部调用 Go 的 `VersionEligibility` / `MergeTargets`，前端只负责展示原因。

### 输入与占位符编辑器

正文是原生 `<textarea>`，负责输入法、撤销、选区、emoji；其下方同尺寸的镜像层
用 SVG 风格的高亮 span 绘制颜色。`（cN）` 后缀由 `visibility:hidden` 占位，光标
进入对应占位符时才显示，保证镜像与 textarea 换行一致。组合输入期间临时显示
textarea 自身文字并隐藏镜像，避免与浏览器组合 UI 冲突。

## 3. 与 macOS 界面不同的地方

交互逻辑已经按 macOS `Sources/UI` 做过一轮对齐（新建提示词直接进入编辑、显式暂存、
5 分钟自动暂存、关闭先落盘、内联对照、版本树右键菜单、路由选择、工作台菜单等）。
下面只列仍然不同的地方：

- 快捷球的 10 栏位颜色、扇形环、中心标题及空栏位设置入口已按 macOS 逻辑调整；动画和部分图标细节仍按跨平台界面设计。
- 多窗格通过顶部手柄拖动排序；正常点击在活跃窗格替换内容，拖到分隔条才拆新窗格。
- 标签筛选面板可从顶部拖动改高，尺寸保存在布局偏好中。
- 独立窗口由 Wails 管理窗口位置；“隐藏”后再次点标签会重新打开窗口，“点 X 关闭”
  会清除窗口偏好，下次点标签回到嵌入；重启后恢复仍处于独立方式的页面。
- 工作台“停留 1 秒编组”用 HTML5 拖拽 + 1000ms 计时实现；触摸板手感需实机确认。
- 版本树同时保留节点文字、底部详情条和悬停卡片；macOS 只画节点并在悬停卡片里放文字。
- 工作台预览是同一窗口里的弹窗，不是独立窗口。
- 设置里的存储位置切换在 Windows 上即时完成（复制、校验、原子替换），macOS 要重启。

## 4. 已自动验证

- `go test ./internal/...`：版本规则、提交/分支/合并/上锁/灰化/虚节点、文件夹垃圾桶、
  工作台与快捷球 JSON、占位符与 UTF-16、切行/对照、导出、v1 迁移、带空洞旧库、
  快照覆盖、损坏/更新 schema 的导入拒绝、种子数据一致性。
- 前端自检 50 项：版本树渲染、占位符颜色与后缀、IME 组合状态、显式暂存（输入时不自动
  暂存）、内联对照、提交、分支/放弃、上锁、折叠/解除、工作台渲染/增删/预览、快捷球栏位、
  设置、新建提示词直接编辑并聚焦标题、嵌套文件夹、文件夹生命周期、多窗格、语言/主题切换、
  布局尺寸。
- 跨端手工核对：Go 生成 v11 库 → macOS 打开并提交 → Go 打开并提交 → macOS 再打开；
  两次 `integrity_check=ok`、`foreign_key_check` 为空，版本名、备注、占位符样式、
  工作台编组、快捷球栏位与 macOS 热键均保持。

## 5. 仍需 Windows 实机确认

见 [../README.md](../README.md) 第 8 节。重点：WebView2 透明快捷球窗口、全局热键
占用、中文输入法、多显示器 / DPI、安装包（NSIS）与 WebView2 缺失处理、安装体积与
内存。

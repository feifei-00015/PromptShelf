# PromptShelf Windows（Go + Wails v3）

这是 PromptShelf 的 Windows 客户端，独立放在 `windows/` 下，不修改 `Sources/`、
`Tests/`、`scripts/` 中的 macOS 源码与构建脚本。业务规则、SQLite 和系统操作在 Go
里实现，界面用 TypeScript + CSS + SVG，由 Wails v3 承载于 Windows WebView2。

当前状态：**Go 规则/存储/服务测试与前端脚本化冒烟测试已通过；Windows 实机安装、
输入法、多显示器 / DPI、快捷球透明窗口与安装包体积仍需在 Windows 10/11 上实测。**
在没有实测数据前，不声称安装包大小或内存优势。

## 1. 环境要求

- Windows 10 22H2 或 Windows 11，x64。ARM64 暂未验证。
- Go 1.26 或更新版本。
- Node.js 20+ 与 npm（只用于构建前端）。
- Wails v3.1.0：`go install github.com/wailsapp/wails/v3/cmd/wails3@v3.1.0`，并运行
  `wails3 doctor`。
- WebView2 Runtime：Windows 11 预装；Windows 10 可能缺失。NSIS 安装包会按 Wails
  官方模板检查并安装 bootstrapper。
- 生成安装包需要 NSIS。最终构建应在 Windows 实机或 Windows CI runner 上完成，
  macOS 上的交叉编译不能当作 Windows 功能验收。

## 2. 构建与运行

在 `windows/` 目录：

```powershell
# 1. 前端依赖与构建
cd frontend
npm install
npm run build
cd ..

# 2. 生成 Wails 绑定（Go 服务或 DTO 变化后执行）
wails3 generate bindings -ts -d ./frontend/bindings

# 3. 开发运行
wails3 dev

# 4. 生产构建（x64）
wails3 build

# 5. 生成 NSIS 安装包
wails3 package
```

`wails3 build` 会把前端资源和可执行文件一起打包，产物在 `windows/bin/`；
安装包由 `windows/build/windows/nsis/project.nsi` 生成。所有依赖版本固定在
`go.mod` / `go.sum` 和 `frontend/package-lock.json`。

也可以直接验证 Go 二进制：

```powershell
go build -o bin/promptshelf.exe .
.\bin\promptshelf.exe
```

## 3. 测试

```powershell
# 先构建前端：main.go 的 go:embed 需要 frontend/dist 存在。
cd frontend
npm install
./node_modules/.bin/tsc --noEmit
npm run build
cd ..

# Go：规则、SQLite、v12 迁移、服务操作、快照与跨端兼容样例
go test ./internal/... -count=1

# Go 静态检查（不要用 ./...，模板里的 build/ios 是只给 iOS 构建的占位 main）
go vet ./internal/... .

# 或者用 Taskfile 一次跑前端构建、Go 测试与 vet
wails3 task test
```

### 脚本化界面冒烟测试

前端自带一个只读/隔离数据使用的自检脚本，启动时通过环境变量开启：

```powershell
$env:LOCALAPPDATA = "$env:TEMP\PromptShelf-SelfTest"
$env:PROMPTSHELF_SELFTEST = "1"
.\bin\promptshelf.exe
```

它会自动走一遍：打开示例提示词的版本树、占位符配色与后缀显隐、IME 组合状态、
显式暂存与“输入时不会自动暂存”、内联版本对照、提交、分支 / 放弃暂存、上锁 / 解锁、
折叠 / 解除折叠、工作台渲染 / 卡片增删 / 生成预览、快捷球设置、设置弹窗、新建提示词
直接进入编辑、嵌套文件夹渲染、文件夹创建 / 移入垃圾桶 / 永久删除、多窗格拆分与关闭、
语言与主题切换。结果写到：

```text
%LOCALAPPDATA%\PromptShelf\client.log
```

搜索 `SELFTEST SUMMARY`。2026-12-01 在 macOS WebKit 上运行的结果为
`50/50 passed`；这不是 Windows WebView2 的验收结果。

## 4. 目录

```text
windows/
  main.go                    Wails 应用入口、主窗口、快捷球窗口、全局快捷键
  internal/domain/           纯规则：模型、版本资格、占位符、切行/对照、工作台、导出
  internal/store/            SQLite 连接、v2–v12 迁移、SQL、快照、示例数据、同步
  internal/app/              绑定给前端的服务：用户操作、偏好、窗口/剪贴板协调
  internal/platform/         Windows 鼠标位置、系统语言；其他平台有开发用兜底
  frontend/src/              TypeScript/CSS/SVG 界面
  frontend/bindings/         wails3 generate bindings -ts 生成的绑定（随源码提交）
  testdata/                  无个人数据的 JSON 样例
  build/                     Wails 构建配置、图标、NSIS 脚本
```

依赖方向：`frontend → Wails 调用边界 → internal/app → internal/domain/store`。
SQLite 写入和版本规则只在 Go 中实现，TypeScript 不重复判断。Swift 文件到 Go 文件的
对应关系、事务/UTF-16/JSON 边界等实现取舍见
[docs/implementation-notes.md](docs/implementation-notes.md)。

## 5. 数据兼容

- 默认数据库：`%LOCALAPPDATA%\PromptShelf\prompts.sqlite`。设置里可改到任意本地
  文件夹；切换时用 SQLite `VACUUM INTO` 写临时文件、校验后再原子替换。
- 当前直接读写 macOS 版的 `PRAGMA user_version=12`。旧于 v11 的库会提示先用
  macOS 版升级，不会被当成空库；高于 v12 的库会停止写入并提示升级客户端。
- 打开连接启用 `foreign_keys=ON`、`journal_mode=WAL`。事务失败回滚。
- 整型 ID 在 Go 内是 `int64`，经 JSON 边界以十进制字符串传递，避免超过
  JavaScript 安全整数范围。
- 时间字段保持 SQLite `REAL` 的 Unix **秒**（带小数），读写不丢精度。
- `PlaceholderStyle.location/length` 是 UTF-16 偏移。Go 在字节 / UTF-16 之间显式
  转换；中文、emoji、换行均有测试。
- `workbench.data` / `quick_ball.data` 保持 macOS 的 JSON 形状。工作台仍支持旧
  `entries` 结构迁移；快捷球写回时保留 macOS 的 `keyCode/key/modifiers`，Windows
  热键单独存于本地偏好，不写进数据库。
- 快照使用 `VACUUM INTO`，替换前校验 `integrity_check`，并清理目标位置残留的
  `-wal` / `-shm`。不要在 Windows 与 macOS 上同时打开网络共享里的同一个活动库。

跨端核对可以复现：在 macOS 仓库根目录执行

```bash
./windows/scripts/cross-check-macos.sh
```

脚本用真实的 `Sources/Core` 编译验证器，依次走 Go 建库 → macOS 打开并提交 → Go
重新打开并提交 → macOS 再打开，并核对占位符样式、工作台编组和快捷球 JSON。2026-11-30
的结果为 `cross-platform check passed`。具体步骤：

1. Go 写入 v11 示例库 → macOS `LibraryStore` 打开，`integrity_check=ok`、
   `foreign_key_check` 为空，提交新版本；
2. macOS 提交后 → Go 重新打开，版本数、分支、折叠组、工作基线一致，再提交；
3. macOS 再次打开 Go 写入的库，17 个版本、最新版本名/备注、占位符 UTF-16 样式、
   工作台编组、快捷球栏位与 macOS 热键均正确。

## 6. 功能对照

| 模块 | 状态 |
| --- | --- |
| 资源管理器：多级文件夹、搜索、标签筛选、垃圾桶、拖动移动 | 已实现；搜索与标签筛选按 macOS 的方式过滤树并自动展开，文件夹循环移动由 Go 拒绝 |
| 草稿 / 提交 / 自动保存 / 切换前提交·放弃·取消 | 已实现；显式 `Ctrl+S` 暂存，每 5 分钟自动暂存一次，关闭窗口 / 切换窗格 / 退出前落盘 |
| 操作逻辑对齐 macOS | 见第 6.1 节；布局与动画仍按 Windows 客户端重新设计 |
| 多窗格：并排、独立状态、拖动调序、分隔条拆分 | 已实现 |
| 版本树：分支轨道、深度、折叠组、灰化、合并虚线、上锁、虚节点 | 已实现；节点操作走 Go 规则 |
| 版本对照 | 已实现；与 macOS 一致，在编辑区内联切换，不再打开独立弹窗 |
| 工作台：卡片、导入副本、编组、换序、收起、预览、替换、另存 | 已实现；加入提示词优先填第一个空模块 |
| 快捷球：全局热键、10 栏位、扇形环、键盘选择、Esc/失焦关闭 | 界面与设置已实现；Windows 实机需复验 |
| 设置：与 macOS 相同的五段式页面（数据存储、导出、语言、主题、高亮色） | 已实现；不再显示 macOS 设置里没有的快捷键 / 关于 / 调色板 / 导入分区 |
| 独立窗口：版本树 / 工作台 / 快捷球，关闭与隐藏区别 | 已实现；关掉窗口后下次单击回到嵌入，隐藏后下次单击重新打开窗口 |
| 导出 Markdown 到 `Downloads\PromptShelf` | 已实现（Go 规则，含 Windows 保留名/非法字符） |

### 6.1 与 macOS 操作逻辑的对应

这一轮按 macOS `Sources/UI` 的交互逐项对照，Windows 端已与 macOS 对齐的行为：

- **新建提示词**：点 `+` 立即创建并打开编辑器，标题自动聚焦；不再先弹“输入标题”对话框。
- **草稿与暂存**：输入只改本地草稿；`Ctrl+S` 暂存，每 5 分钟自动暂存一次；切换窗格、
  切换提示词、关闭窗格、关闭窗口、退出前都会先落盘。关闭窗口由前端先 flush 再退出，
  Go 侧 4 秒超时兜底。
- **版本树**：单击折叠组代表节点展开 / 收起；`Ctrl` 单击多选后可折叠；整体不可折叠时
  自动退化为“折叠中间连续节点”；右键菜单按节点状态只显示可用项；放弃暂存、彻底删除
  都有确认框。
- **版本选择**：单击过去节点只读预览；单击分支末端先暂存草稿，再按需要弹出
  “提交后切换 / 放弃修改并切换 / 取消”。
- **版本对照**：与 macOS 一样在编辑区内联显示，可随时退出；只读节点也保留复制、新建分支、
  合并、解锁、恢复灰色节点等操作。
- **新建分支 / 合并**：先暂存草稿；草稿与工作起点不同会先询问；合并会在弹窗内提示
  “当前草稿会被替换”。
- **提交**：简要备注为空时“确认提交”禁用，回车确认；提交前先保存简介 / 作者。
- **资源管理器**：搜索和标签筛选过滤整棵树并自动展开，而不是平铺结果；右键菜单按
  macOS 的条目与措辞排列；删除提示词 / 文件夹后关闭对应编辑窗格。
- **工作台**：右键菜单、整组选中、复制正文 / 整组、全部展开 / 收起、清空确认、
  加入第一个空模块、另存后“查看新提示词 / 继续编辑工作台”提示、纯文本预览开关对齐。
- **独立窗口**：从功能区拖出后，下一次点标签重新打开窗口；点窗口 X 关闭后恢复为嵌入。
- **快捷球**：10 个栏位按固定琥珀到深蓝色带排列，扇形卡片沿圆弧展开，中心显示选中标题；
  再次按全局热键隐藏，Esc、点空白处、失焦关闭；空栏位时打开设置页；复制后焦点回到原应用。
- **快捷键**：`Ctrl+S` 暂存、`Ctrl+Shift+C` 复制正文、`Ctrl+Enter` 提交、`Ctrl+F` 搜索、
  `Ctrl+,` 设置；`⌘` 系列按 Windows 习惯映射为 `Ctrl`。

仍有意保留的差异：动画与部分图标细节；独立窗口由 Wails 管理；工作台预览使用同一
窗口内的弹窗；存储位置切换即时生效。主要按钮区域、顺序和标签面板拖动高度已按 macOS
调整。数据格式、版本规则、占位符与工作台 JSON 仍与 macOS 共用。

## 7. 已知限制与待验收项

- **未在 Windows 实机运行**：本仓库当前在 macOS 上完成开发。Wails 在 macOS 上使用
  WebKit，Windows 用 WebView2；两者对透明窗口、全局快捷键占用、输入法组合、
  DPI 缩放的行为不同，必须按第 8 节逐项验收。
- 快捷球窗口使用 `BackgroundTypeTransparent` + 无边框 + 置顶 + 不进任务栏；Windows
  10 的透明合成和点击穿透手感需要实测。若透明失败，退化方案是不透明圆角浮层。
- Windows 全局快捷键注册失败（被其他程序占用）会提示原因并保留旧快捷键；具体
  占用组合需在 Windows 上测试。
- 没有自动更新、账号、服务器或 Docker。共享目录同步第一版范围和限制见 [试用说明](../docs/sync-v1.md)。
- 只构建 x64；ARM64 待 x64 验收后评估。
- 安装包大小、首次启动时间、空闲/典型内存、WebView2 子进程内存尚未测量。
- 占位符编辑器使用 textarea + 同尺寸高亮镜像：原生撤销、选区、输入法由浏览器
  提供；组合输入期间临时显示 textarea 自身文字。已在 macOS WebKit 自检中验证
  状态切换，Windows IME 仍需人工验证。
- 导入数据库接受 v11、v12 快照；导入是“替换”，不是表级合并，会先备份当前库。

## 8. Windows 实机验收清单

1. Windows 10 22H2 与 Windows 11 各一台，x64；干净用户配置安装、卸载、重装。
2. 中文输入法：在占位符前后、占位符内部、emoji 旁输入；确认组合文字可见、撤销
   正常、选区不跳动、`（cN）` 后缀在光标进入时出现。
3. 多显示器与 100% / 150% / 200% DPI：主窗口、独立窗口、快捷球位置与大小。
4. 拖拽：提示词到文件夹 / 根目录、文件夹移动、工作台卡片换序与停留编组、拖到
   分隔条拆窗格。
5. 剪贴板：普通复制正文去掉 `【】` 与 `（cN）`；快捷球复制原正文，正文为空时复制标题；验证点选、数字键、Tab + Enter。
6. 全局快捷键：唤出、再按隐藏、Esc 关闭、失焦关闭、鼠标点选后焦点回到原应用；
   换一个被占用的组合确认提示。
7. 关闭 / 重开：草稿、窗口方式、面板宽度、主题、语言、存储位置。
8. 数据：把 macOS 的一致性快照复制到 Windows，编辑并提交，再回 macOS 打开；
   比较表内容与 `workbench` / `quick_ball` JSON。
9. 记录安装包字节数、安装后磁盘占用、首次启动时间、空闲内存、大版本树内存。
10. 断开网络启动一次，确认无 CDN / 同步依赖。

## 9. 本机构建与测试记录（2026-12-01，非 Windows 实机验收）

| 项目 | 结果 |
| --- | --- |
| Go 测试 | `go test ./internal/... -count=1` 全部通过（domain / store / app） |
| Go 静态检查 | `go vet ./internal/... .` 通过 |
| 前端类型检查 | `tsc --noEmit` 通过 |
| 前端生产构建 | Vite 8 构建通过，JS 269.57 KB（gzip 83.22 KB），CSS 36.89 KB（gzip 7.67 KB） |
| 界面自检 | `PROMPTSHELF_SELFTEST=1`，macOS WebKit：50/50 通过 |
| Wails 官方构建（macOS arm64） | `wails3 build` 通过，`bin/promptshelf` 13,747,986 字节 |
| Windows x64 交叉构建 | `GOOS=windows GOARCH=amd64 wails3 task windows:build ARCH=amd64` 通过，`bin/promptshelf.exe` 15,471,616 字节，PE32+ GUI |
| Windows 安装包 | **未构建**（需要 Windows + NSIS；当前环境没有 Windows 实机） |
| Windows 实机运行 | **未执行** |

交叉构建只证明代码能编译成 Windows PE，不证明 WebView2 界面、透明窗口、热键、
输入法或 DPI 行为。安装包大小、安装后占用、首次启动时间与内存须在 Windows 上
按第 8 节测量。

## 10. 发布

`wails3 package` 在 `windows/build/windows/nsis/` 生成安装包。交付时同时保留
`windows/` 源码、`go.sum`、`frontend/package-lock.json`、构建/测试命令、安装包与
版本号，以及第 6 节功能清单和仍存在的限制。Git 只提交源码、锁文件、Wails 构建
配置和无个人信息的测试样例；`bin/`、`frontend/node_modules`、`frontend/dist`、
临时数据库与真实用户数据不提交。

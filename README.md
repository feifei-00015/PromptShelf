<div align="center">

# PromptShelf

**把提示词当成代码来管理。**

在 Mac 和 Windows 上管理提示词，保留每一次提交，随时组合和调用。

<a href="https://feifei-00015.github.io/PromptShelf/"><img src="docs/demo-cover.jpg" width="760" alt="播放 PromptShelf 中文功能演示，时长 2 分 57 秒"></a>

**[▶ 在线看完整演示 · 02:57](https://feifei-00015.github.io/PromptShelf/)**　·　[从 01:57 看定时投递](https://feifei-00015.github.io/PromptShelf/#delivery)　·　[下载 1080p 视频](https://github.com/feifei-00015/PromptShelf/releases/download/v0.1.17/PromptShelf-Demo-zh-CN.mp4)

[下载最新版](https://github.com/feifei-00015/PromptShelf/releases/tag/v0.1.17) · [定时投递](#定时投递) · [快速开始](#快速开始) · [macOS 使用说明](macos/README.md) · [Windows 使用说明](windows/README.md) · [跨设备同步教程](docs/sync-setup.md) · [更新记录](CHANGELOG.md) · [开发指南](docs/development.md)

</div>

## PromptShelf 是什么

PromptShelf 是一款本地优先的提示词管理器。你可以把聊天记录里反复用到的指令整理成一套自己的提示词库。比如，给同一份周报保留「团队详版」和「管理层摘要」两个分支，比较哪次修改更有效，再把常用的写作要求拿去生成下一份报告。

单机使用无需注册，断网也能编辑、查版本和复制。需要在另一台电脑接着工作时，可以自行开启同步，选择 Syncthing 或网盘传递数据。

## 定时投递

想每天早上收到一份开发日报，或者每隔两小时检查一次构建进度？在右侧打开「定时投递」，一张卡片就能安排好。

1. **写一条提示词。** 直接输入，或从左侧拖入一条已有提示词。可以临时修改，原文保持不变。
2. **选平台和对话。** 例如把进度检查发到 Codex 的「项目进度」会话，同时让 Antigravity 新建会话。每个平台都能单独指定去向。
3. **设好时间，确认启用。** 支持仅一次、每天或固定间隔。确认后卡片转为只读，可折叠查看。

<p align="center">
  <img src="docs/delivery-macos.png" width="900" alt="macOS 定时投递面板，分别设置每两小时检查构建、每天生成日报、单次检查发布清单">
  <br>
  <sub>右侧三张任务卡分别演示间隔、每日和单次投递。<a href="https://feifei-00015.github.io/PromptShelf/#delivery">观看操作演示 ↗</a></sub>
</p>

任务只在设置它的电脑上运行。请保持电脑唤醒、PromptShelf 开启，并按提示完成客户端登录和授权。Codex 任务入队后会继续核对执行结果，无法确认时不会自动重发。

> 定时投递请使用 [macOS 0.1.17 或 Windows 1.0.13 预览版 7 安装包](https://github.com/feifei-00015/PromptShelf/releases/tag/v0.1.17)。当前公开源码尚未包含此功能。

## 快速开始

1. 按 [macOS 安装说明](macos/README.md#安装与首次启动) 或 [Windows 安装说明](windows/README.md#安装与首次启动) 安装并启动。如果你下载的是 GitHub 源码压缩包，请先按[源码构建步骤](#从源码构建)生成应用。
2. 展开「示例」，打开「周报生成」，在版本树里选一个历史节点，点「对照」查看变化。
3. 把「周报生成」和「风格与禁止事项」拖进工作台，点「生成预览」，替换占位符后复制成品。
4. 需要换电脑继续工作时，再按[跨设备同步教程](docs/sync-setup.md)设置。

## 主要功能

### 轻量安装，本地运行（历史版本实测）

| 平台 | 安装包大小 | 运行时 CPU 占用 |
| --- | ---: | --- |
| macOS 0.1.10 · Apple 芯片与 Intel 通用 | 5.31 MiB | 平均约 **4.8%**（单核口径） |
| Windows 1.0.11 · x64 | 8.18 MiB | 暂无 Windows 实机数据 |

安装包大小取自上表所列版本的构建产物。CPU 数据来自一台 Apple M4、macOS 15.3.2 的电脑，连续观察运行中的 PromptShelf 主进程 60 秒，累计消耗约 2.87 秒 CPU 时间，以一个逻辑核心为 100%。这是一次运行样本，编辑、预览和同步时的实际占用会变化。

### 像用 Git 一样管理提示词版本

用文件夹和标签整理用途，用简介和作者记录背景。每次提交都在版本树上留下一个节点。想尝试新写法，就从已有节点开分支，逐行对照改动，再决定是否合并。整个过程都能在界面里完成，无需安装 Git。

### 工作台让一套模块适配多种任务

把「角色」「任务」「限制条件」「输出格式」分别存成提示词。拖进工作台后可以编组、换序，一次填好重复的 `【项目名】`，一键生成预览。把「周报表格」换成「汇报提纲」，就能复用同一套要求准备会议发言。

### 快捷悬浮球，10 条常用提示词随手复制

写邮件、构思文案或审查代码时，按全局快捷键就能在鼠标旁展开快捷球。最多固定 **10 条**提示词，点选一条即可复制，再按 `⌘V` 或 `Ctrl+V` 粘贴到当前应用。

### 跨设备自动同步，传输方式自己选

Mac 和 Windows 各自保留本地库。首次配对后，PromptShelf 自动识别来自另一台设备的已保存变更，同步提示词、标签、简介、作者和版本树。可用 Syncthing 直接在设备间传输，也可使用支持双向同步的网盘文件夹。两边离线改了同一条时，可以对照内容再选保留哪份。

[用 Syncthing 连接两台电脑](docs/sync-setup.md#使用-syncthing) · [用百度网盘同步空间或其他网盘](docs/sync-setup.md#使用百度网盘同步空间)

<p align="center">
  <img src="docs/素材/mac/主页面.png" width="880" alt="PromptShelf macOS 主界面">
  <br>
  <sub>macOS 主界面：左侧资源管理器、中间多窗格编辑区、右侧版本树与功能区</sub>
</p>

## 两端一览

| | macOS | Windows |
| --- | --- | --- |
| 最新安装包 | **0.1.17** | **1.0.13 预览版 7** |
| 仓库源码 | 0.1.10 | 1.0.11 |
| 技术栈 | SwiftUI + AppKit + 系统 SQLite3 | Go + Wails v3 + TypeScript + WebView2 |
| 系统要求 | macOS 14 或更新 | Windows 10 22H2 / Windows 11，x64 |
| 安装方式 | DMG 拖入「应用程序」 | NSIS 安装包 |
| 数据位置 | `~/Library/Application Support/PromptShelf/prompts.sqlite` | `%LOCALAPPDATA%\PromptShelf\prompts.sqlite` |
| 完整说明 | [macOS 使用说明](macos/README.md) | [Windows 使用说明](windows/README.md) |

两台电脑各自保留本地库。日常变更和全库快照都通过同步文件夹传递。

在两台电脑间切换时，留意这三处差异。

- 快捷键：macOS 以 `⌘` 为主，Windows 以 `Ctrl` 为主（例如暂存分别是 `⌘S` 和 `Ctrl+S`）。
- 工作台预览：macOS 打开独立预览窗口；Windows 在同一窗口内用弹窗预览。
- 存储位置切换：macOS 退出并重新打开应用后生效；Windows 立即使用新位置。

## 核心能力

| 能力 | 你可以做什么 | 在哪里看 |
| --- | --- | --- |
| **资源管理器** | 多级文件夹、整树搜索、拖动移动、悬停预览、标签筛选、垃圾桶恢复 | [macOS](macos/README.md#资源管理器) · [Windows](windows/README.md#资源管理器) |
| **多窗格编辑** | 并排打开多条提示词，每个窗格独立编辑、独立提交，拖到分隔条即可拆窗格 | [macOS](macos/README.md#编辑区与多窗格) · [Windows](windows/README.md#编辑区与多窗格) |
| **版本树** | 分支、版本命名、合并、折叠、灰化、上锁、彻底删除，可回看保留的历史节点 | [macOS](macos/README.md#版本树) · [Windows](windows/README.md#版本树) |
| **版本对照** | 在编辑区内联查看当前版本与上一版的逐行差异 | [macOS](macos/README.md#版本对照) · [Windows](windows/README.md#版本对照) |
| **占位符** | `【名称】`、`【名称（cN）】` 彩色标记，复制时自动剥离；最多 20 种全局颜色 | [macOS](macos/README.md#占位符) · [Windows](windows/README.md#占位符) |
| **工作台** | 卡片式拼接、编组、换序、生成预览、批量替换占位符、另存为新提示词 | [macOS](macos/README.md#工作台) · [Windows](windows/README.md#工作台) |
| **快捷球** | 10 个栏位、鼠标旁扇形展开、点选或键盘选择后直接复制 | [macOS](macos/README.md#快捷球) · [Windows](windows/README.md#快捷球) |
| **定时投递** | 指定平台、对话和发送时间，按任务查看投递状态 | [界面与用法](#定时投递) |
| **跨端同步** | 共享目录自动同步、完整快照覆盖、冲突待处理面板 | [设置教程](docs/sync-setup.md) · [同步说明](docs/sync.md) |

## 界面预览

<p align="center">
  <img src="docs/素材/win/主页面.png" width="780" alt="PromptShelf Windows 主界面">
  <br>
  <sub>Windows 客户端：同一套数据模型，按 Windows 交互习惯重新实现的界面</sub>
</p>

<p align="center">
  <img src="docs/素材/mac/工作台合成提示词并且可以修改占位符.png" width="820" alt="工作台生成预览">
  <br>
  <sub>工作台生成预览：模块之间空一行拼接，按名称批量替换占位符</sub>
</p>

## 文档导航

初次体验可以先看对应平台的使用说明。想了解为什么两台电脑可以离线编辑同一条提示词，推荐阅读[开发指南](docs/development.md)。

| 文档 | 内容 | 适合谁 |
| --- | --- | --- |
| **[主要功能](#主要功能)** | 安装包大小、CPU 实测、版本管理、工作台、快捷球和同步 | 初次了解 PromptShelf 的用户 |
| **[跨设备同步教程](docs/sync-setup.md)** | Syncthing 配对、百度网盘同步空间、首轮对齐和排错 | 需要在两台电脑间切换的用户 |
| **[macOS 使用说明](macos/README.md)** | 安装、首次启动、界面地图、全部功能、快捷键、数据位置、构建与故障排查 | macOS 用户、Swift 开发者 |
| **[Windows 使用说明](windows/README.md)** | 安装、首次启动、界面地图、全部功能、快捷键、数据兼容、构建、测试与实机验收清单 | Windows 用户、Go / TypeScript 开发者 |
| **[更新记录](CHANGELOG.md)** | 每个已发布版本中用户可见的变化 | 所有人 |
| **[开发指南](docs/development.md)** | 从一份周报看双端架构、版本树、模块复用与离线同步 | 对项目设计感兴趣的读者 |
| [同步说明](docs/sync.md) | 共享目录同步的工作方式、完整快照与冲突处理 | 需要跨设备同步的用户 |
| [同步邮箱设计](docs/sync-mailbox-design.md) | 同步协议的文件格式、回执与代次设计 | 深入同步实现的开发者 |
| [完整快照设计](docs/sync-full-snapshot-design.md) | 全量快照的生成、校验与覆盖流程 | 深入同步实现的开发者 |

## 从源码构建

### macOS

```sh
cd macos
./scripts/test.sh          # 规则与界面状态测试
./scripts/build-app.sh     # 生成 build/PromptShelf.app
open build/PromptShelf.app
./scripts/package-dmg.sh   # 生成 build/release/PromptShelf-<版本>.dmg
```

### Windows

```powershell
cd windows
cd frontend
npm install
npm run build
cd ..
wails3 task test
wails3 task windows:build ARCH=amd64
wails3 package
```

安装包输出到 `windows/bin/PromptShelf-Windows-<版本>-amd64-installer.exe`。完整环境要求和实机验收步骤见 [Windows 使用说明](windows/README.md#安装与首次启动)。

## 仓库结构

| 路径 | 内容 |
| --- | --- |
| [macos/](macos/README.md) | SwiftUI / AppKit 源码、资源、本地化、测试和 DMG 构建脚本 |
| [windows/](windows/README.md) | Go 服务、TypeScript 界面、SQLite 兼容层、测试和 NSIS 安装包配置 |
| [docs/](docs/development.md) | 架构设计、同步协议和界面截图 |
| [docs/素材/](docs/素材) | 按平台分目录的功能截图；两端文件名一一对应 |
| [CHANGELOG.md](CHANGELOG.md) | 用户可见的版本变化 |

## 数据与同步边界

- 每台设备使用自己的本地 `prompts.sqlite`，默认放在各自的用户数据目录。
- 同步时两端选择同一个可读写的共享目录，应用在其中维护 `PromptShelfSync` 通道。
- **不要**把网络共享中的同一份活动数据库同时作为两端的数据库位置；共享目录只用于传递同步文件。
- 完整快照会覆盖目标设备的提示词库，覆盖前自动备份为 `prompts.before-full-sync-*.sqlite`。
- 详细规则、冲突处理和限制见 [同步说明](docs/sync.md)。

## 公开源码版本状态

- **macOS 0.1.10**：功能完整，DMG 使用临时签名，尚未经过 Apple 公证。
- **Windows 1.0.11**：x64 构建与 NSIS 安装包可用，界面已按 macOS 的操作逻辑逐项对齐；输入法、多显示器 / DPI、快捷球透明窗口等仍建议按 [实机验收清单](windows/README.md#实机验收清单) 复验。
- 两端版本树均为本地能力，不连接 GitHub；没有账号、云服务或自动更新。

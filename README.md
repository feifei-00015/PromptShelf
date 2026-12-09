# PromptShelf

提示词管理器，分别提供原生 macOS 客户端和 Go + Wails Windows 客户端。两个客户端独立构建，共用 SQLite 数据格式和共享目录同步协议。

## 仓库结构

| 路径 | 内容 |
| --- | --- |
| [macos/](macos/README.md) | SwiftUI/AppKit 源码、资源、测试和 DMG 构建脚本 |
| [windows/](windows/README.md) | Go 服务、TypeScript 界面、测试和 Windows 安装包配置 |
| [docs/](docs/development.md) | 双端开发约定、同步与发布流程、界面示例 |
| [CHANGELOG.md](CHANGELOG.md) | 用户可见的版本变化 |

## 开发入口

```sh
cd macos
./scripts/test.sh
./scripts/build-app.sh
./scripts/package-dmg.sh
```

```sh
cd windows
go test ./internal/... -count=1
cd frontend && npx tsc --noEmit && cd ..
wails3 task windows:build ARCH=amd64
```

在 macOS 上运行 `./windows/scripts/cross-check-macos.sh`，核对两端读写同一数据库格式后的版本树、占位符和工作台数据。构建、安装与实机验收要求分别见 [macOS 说明](macos/README.md)和 [Windows 说明](windows/README.md)。

## 跨端数据边界

每台设备使用自己的本地 `prompts.sqlite`。共享目录只用于同步事件；不要让 Mac 和 Windows 同时打开网络共享中的同一份活动数据库。两端连接时选择同一个共享目录，具体规则见[同步说明](docs/sync.md)。源码提交与发布步骤见[发布流程](docs/release-process.md)。

# 双端开发约定

## 代码边界

- `macos/Sources/Core` 负责 macOS 数据与规则，`macos/Sources/UI` 负责 SwiftUI/AppKit 界面。
- `windows/internal` 负责 Windows 数据与规则，`windows/frontend/src` 负责 TypeScript 界面；前端通过 Wails 服务调用 Go。
- 两端不互相引用运行时代码。需要一致的是 SQLite 数据格式、同步目录协议、示例数据和用户可见行为；不要仅在一端改动这些约定。

## 修改后验证

| 改动范围 | 验证命令 |
| --- | --- |
| macOS 界面或规则 | `cd macos && ./scripts/test.sh && ./scripts/build-app.sh` |
| Windows 界面或规则 | `cd windows && wails3 task test && wails3 task windows:build ARCH=amd64` |
| SQLite、占位符、版本树、工作台或同步协议 | 在两端测试后，从仓库根目录运行 `./windows/scripts/cross-check-macos.sh` |

发布前还需在目标系统实机检查交互。Mac DMG 使用 `cd macos && ./scripts/package-dmg.sh` 生成；Windows 安装包命令和实机验收清单见 [Windows 说明](../windows/README.md)。发布步骤见[发布流程](release-process.md)。

## 数据位置

每台设备运行自己的本地 `prompts.sqlite`。同步时两端选择同一个可读写的共享目录，由应用在目录内创建 `PromptShelfSync`；不要把同一份活动 SQLite 数据库作为两端的数据存储位置。同步规则和冲突处理见[同步说明](sync.md)。

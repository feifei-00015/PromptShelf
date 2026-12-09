# PromptShelf 版本维护与发布

## 文件分工

- `README.md`：双端入口；各端功能、安装和构建方法分别在 `macos/README.md`、`windows/README.md`。
- `CHANGELOG.md`：每次对外发布的用户可见变化；新版本写在旧版本上方。
- Git 提交：记录每一项完成的代码、资源、测试或文档改动。
- Git 标签：固定某次发布对应的源码提交，例如 `v0.1.0`。
- GitHub Release：放发布说明和对应的 DMG；构建产物不放进源码提交。

## 日常开发

1. 开始前运行 `git status`，确认当前分支和未提交文件。
2. 完成一项修改后运行相关测试；macOS 完整检查用 `cd macos && ./scripts/test.sh`，Windows 检查见 `windows/README.md`。涉及数据格式或同步时再运行 `./windows/scripts/cross-check-macos.sh`。
3. 用 `git add <文件或目录>` 选择本次提交的内容，再运行 `git diff --cached --stat` 检查暂存清单。
4. 用说明实际改动的消息执行 `git commit -m "..."`。有 GitHub 远端后再运行 `git push`。

不要把用户数据库、备份、密码或构建产物提交到源码仓库。`macos/build/`、`windows/bin/` 与 `local-notes/` 已被 Git 忽略；`local-notes/` 只在本机保存内部资料，需自行备份。

## 发布 macOS 新版本

1. 在 `macos/Resources/Info.plist` 更新 `CFBundleShortVersionString` 和 `CFBundleVersion`；第一个值用于对外版本号，第二个值每次构建发布时递增。
2. 在 `CHANGELOG.md` 顶部写本版新增、改进和修复；按需更新 `README.md`。
3. 在 `macos/` 运行 `./scripts/test.sh` 和 `./scripts/package-dmg.sh`。后者构建 arm64 与 x86_64 通用 App，并生成 `macos/build/release/PromptShelf-<版本>.dmg`。
4. 检查安装包能打开、功能与发布说明一致，检查 `git status` 和暂存文件，再提交源码与文档。
5. 给该提交打同名标签，例如 `git tag v0.1.0`。配置 GitHub 远端后推送分支和标签。
6. 在 GitHub 创建与该标签对应的 Release，把本次 DMG 作为附件上传，并从 `CHANGELOG.md` 摘录主要变化。

当前构建脚本使用临时代码签名，没有 Apple 开发者证书公证；对外发布时应在说明中保留首次打开方法。不要把已生成但早于源码变更的旧 DMG 当作新版本发布。

## 发布 Windows 新版本

1. 在 `windows/build/config.yml` 和 `windows/build/windows/info.json` 更新 Windows 版本信息，并更新 `CHANGELOG.md`。
2. 在 `windows/` 运行 `wails3 task test`；涉及数据格式或同步时，回到仓库根目录运行 `./windows/scripts/cross-check-macos.sh`。
3. 在 Windows 或有 NSIS 的构建环境生成 x64 安装包，命令和实机验收清单见 [Windows 说明](../windows/README.md)。
4. 在 Windows 实机安装、卸载、重装并检查输入法、快捷球、缩放和同步，再提交源码与发布说明。构建产物不进入 Git。

# PromptShelf 版本维护与发布

## 文件分工

- `README.md`：项目当前功能、安装和构建方法。
- `CHANGELOG.md`：每次对外发布的用户可见变化；新版本写在旧版本上方。
- Git 提交：记录每一项完成的代码、资源、测试或文档改动。
- Git 标签：固定某次发布对应的源码提交，例如 `v0.1.0`。
- GitHub Release：放发布说明和对应的 DMG；构建产物不放进源码提交。

## 日常开发

1. 开始前运行 `git status`，确认当前分支和未提交文件。
2. 完成一项修改后运行相关测试；完整检查用 `./scripts/test.sh`。
3. 用 `git add <文件或目录>` 选择本次提交的内容，再运行 `git diff --cached --stat` 检查暂存清单。
4. 用说明实际改动的消息执行 `git commit -m "..."`。有 GitHub 远端后再运行 `git push`。

不要把用户数据库、备份、密码、构建缓存或 DMG 提交到源码仓库。`build/` 与 `local-notes/` 已被 Git 忽略；`local-notes/` 只在本机保存内部资料，需自行备份。

## 发布新版本

1. 在 `Resources/Info.plist` 更新 `CFBundleShortVersionString` 和 `CFBundleVersion`；第一个值用于对外版本号，第二个值每次构建发布时递增。
2. 在 `CHANGELOG.md` 顶部写本版新增、改进和修复；按需更新 `README.md`。
3. 运行 `./scripts/test.sh` 和 `./scripts/package-dmg.sh`。后者构建 arm64 与 x86_64 通用 App，并生成 `build/release/PromptShelf-<版本>.dmg`。
4. 检查安装包能打开、功能与发布说明一致，检查 `git status` 和暂存文件，再提交源码与文档。
5. 给该提交打同名标签，例如 `git tag v0.1.0`。配置 GitHub 远端后推送分支和标签。
6. 在 GitHub 创建与该标签对应的 Release，把本次 DMG 作为附件上传，并从 `CHANGELOG.md` 摘录主要变化。

当前构建脚本使用临时代码签名，没有 Apple 开发者证书公证；对外发布时应在说明中保留首次打开方法。不要把已生成但早于源码变更的旧 DMG 当作新版本发布。

## 首次上传当前仓库

这个仓库已经有 Git 开发历史。当前工作位于 `feature/history-nodes`，`master` 尚未包含它。首次上传前，应先把当前 Mac 本地版的必需源码、资源、测试和文档整理并提交，确认构建通过，再将发布提交纳入默认分支并标记 `v0.1.0`。目前没有配置 GitHub 远端，上传需要在创建空仓库后进行。

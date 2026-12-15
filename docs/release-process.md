# PromptShelf 版本维护与发布

一份发布包含四样东西：**源码提交、版本号、安装包、发布说明**。构建产物不进入 Git；Git 标签固定某次发布对应的源码，GitHub Release 放发布说明和安装包。

[返回文档首页](../README.md) · [macOS 使用说明](../macos/README.md) · [Windows 使用说明](../windows/README.md) · [开发指南](development.md) · [更新记录](../CHANGELOG.md)

## 文件分工

| 文件 | 作用 |
| --- | --- |
| `README.md` | 双端入口、版本一览、核心能力和文档索引 |
| `macos/README.md` | macOS 安装、功能、构建与故障排查 |
| `windows/README.md` | Windows 安装、功能、数据兼容、构建与验收 |
| `CHANGELOG.md` | 每次对外发布的用户可见变化；新版本写在旧版本上方 |
| Git 提交 | 记录每一项完成的代码、资源、测试或文档改动 |
| Git 标签 | 固定某次发布对应的源码提交，例如 `v0.1.10` |
| GitHub Release | 发布说明和对应安装包 |

## 发布前检查清单

- [ ] 功能改动已在目标系统上跑通；涉及数据格式或同步时，`./windows/scripts/cross-check-macos.sh` 通过。
- [ ] `CHANGELOG.md` 已写本版新增、改进和修复。
- [ ] `macos/README.md` / `windows/README.md` 的功能、快捷键、限制与截图和实际界面一致。
- [ ] 版本号已在对应位置更新：macOS 的 `Info.plist`，Windows 的 `build/config.yml` 与 `build/windows/info.json`。
- [ ] `git status` 中没有数据库、备份、`macos/build/`、`windows/bin/`、`frontend/node_modules/` 或 `frontend/dist/`。
- [ ] 安装包能在干净用户配置下安装、启动、卸载。
- [ ] 发布说明中的安装步骤、首次打开提示和已知限制与实际行为一致。

## 发布 macOS 新版本

1. **更新版本号**：在 `macos/Resources/Info.plist` 修改
   - `CFBundleShortVersionString`：对外版本号，例如 `0.1.10`；
   - `CFBundleVersion`：构建号，每次发布递增的整数。
2. **更新文档**：在 `CHANGELOG.md` 顶部写本版变化；按需更新 `macos/README.md` 和根 README 的版本表。界面有变化时替换 `docs/素材/mac/` 下的截图。
3. **运行测试与构建**：

   ```sh
   cd macos
   ./scripts/test.sh
   ./scripts/package-dmg.sh
   ```

   `package-dmg.sh` 会构建 arm64 + x86_64 通用 App，生成 `macos/build/release/PromptShelf-<版本>.dmg`，并打印版本、包大小和 SHA-256。
4. **验收安装包**：挂载 DMG，拖入「应用程序」，在干净用户配置下首次启动；检查 Gatekeeper 提示、示例数据、版本树、工作台、快捷球和同步页面。确认功能与发布说明一致。
5. **提交源码与文档**：

   ```sh
   git add README.md CHANGELOG.md macos docs
   git diff --cached --stat
   git commit -m "Release PromptShelf Mac 0.1.10"   # 版本号按实际替换
   ```

6. **打标签并推送**：

   ```sh
   git tag v0.1.10   # 版本号按实际替换
   git push
   git push --tags
   ```

7. **创建 GitHub Release**：选择对应标签，标题写版本号；正文从 `CHANGELOG.md` 摘录主要变化，附上本次 DMG。首次打开说明必须保留：应用使用临时签名、没有公证，需要右键「打开」或在「隐私与安全性」中放行。

不要把已生成但早于源码变更的旧 DMG 当作新版本发布。发布后如果又改了源码，需要重新递增构建号并重新打包。

## 发布 Windows 新版本

1. **更新版本号**：同时修改
   - `windows/build/config.yml` 的 `info.version`；
   - `windows/build/windows/info.json` 的 `fixed.file_version`、`fixed.product_version` 和 `info.0409` 中的版本字段。
2. **更新文档**：在 `CHANGELOG.md` 顶部写本版变化；更新 `windows/README.md` 的状态、限制和截图。Windows 与 macOS 的行为差异要写清楚。
3. **运行测试**：

   ```powershell
   cd windows
   wails3 task test
   ```

   涉及数据格式或同步时，回到仓库根目录运行 `./windows/scripts/cross-check-macos.sh`。
4. **构建安装包**：在 Windows 实机或 Windows CI runner 上执行：

   ```powershell
   wails3 package
   ```

   输出为 `windows/bin/PromptShelf-Windows-<版本>-amd64-installer.exe`。macOS 上的交叉编译只能证明代码能编译成 Windows PE，不能替代实机验收。
5. **实机验收**：在 Windows 10 22H2 和 Windows 11 上各装一次，按 [实机验收清单](../windows/README.md#实机验收清单) 检查安装 / 卸载、输入法、DPI、拖拽、剪贴板、全局快捷键、关闭重开、跨端数据和断网启动。记录安装包大小、安装后占用、首次启动时间和内存。
6. **提交源码与文档**：

   ```powershell
   git add README.md CHANGELOG.md windows docs
   git diff --cached --stat
   git commit -m "Release PromptShelf Windows 1.0.11"   # 版本号按实际替换
   ```

7. **打标签并创建 Release**：同 macOS。Release 附件放 NSIS 安装包；发布说明注明未签名安装包可能触发 SmartScreen，以及 ARM64 尚未验证。

## 两端同时发布

如果这一版同时改了 macOS 和 Windows：

- 两端版本号可以不同（当前 macOS 0.1.x、Windows 1.0.x），但 `CHANGELOG.md` 要在同一条目里写清两个版本号，例如 `[macOS 0.1.9 / Windows 1.0.11]`。
- 先发布数据格式或同步协议变更的一端时，要确认另一端能读取；不能读取时，发布说明必须写明升级顺序。
- GitHub Release 可以同时附 DMG 和 Windows 安装包，正文分别写两端的变化和限制。
- 根 README 的“两端一览”要同步更新版本号。

## 文档发布检查

发布说明和仓库文档分工不同：

- **CHANGELOG** 写“这一版用户能感知到什么变化”，按版本倒序。
- **平台 README** 写“现在怎么用”，始终描述最新版本，不保留过时截图。
- **开发指南 / 发布流程** 写“怎么改、怎么发”，不重复用户功能细节。

发布前至少检查：

```sh
# 从仓库根目录检查文档中的相对链接和图片是否存在
python3 - <<'PY'
import re, pathlib, urllib.parse
root = pathlib.Path('.')
docs = [root/'README.md', root/'macos/README.md', root/'windows/README.md',
        root/'docs/development.md', root/'docs/release-process.md']
missing = []
for doc in docs:
    text = doc.read_text()
    targets = re.findall(r'!\[[^\]]*\]\(([^)]+)\)', text)
    targets += re.findall(r'<img[^>]+src="([^"]+)"', text)
    targets += re.findall(r'\]\(([^)]+)\)', text)
    for target in targets:
        if target.startswith(('http://', 'https://', 'mailto:', '#')):
            continue
        path = urllib.parse.unquote(target.split('#')[0])
        if path and not (doc.parent / path).exists():
            missing.append((str(doc), target))
print('missing:', missing or 'none')
PY
```

## 常见问题

| 问题 | 处理 |
| --- | --- |
| macOS 首次打开被 Gatekeeper 拦截 | 这是临时签名、未公证的正常现象；发布说明保留右键「打开」和 `xattr` 命令 |
| Windows 安装包被 SmartScreen 拦截 | 未签名安装包的预期行为；确认来源可信后选择「更多信息 → 仍要运行」，正式分发建议代码签名 |
| 安装包比源码旧 | 重新递增构建号 / 版本号并重新打包，不要用旧包配新说明 |
| 同步协议有变更 | 两端都要能读取旧通道；发布说明写清升级顺序，旧版不要继续写同一个共享目录 |
| 截图与界面不一致 | 替换 `docs/素材/<平台>/` 下同名图片，并检查两端的文件名是否仍然一一对应 |

## 发布后

- 在 GitHub Release 上补充安装包校验值（macOS 打包脚本会打印 SHA-256）。
- 观察用户反馈中的安装、同步和输入法问题，必要时发布修订版并在 `CHANGELOG.md` 记录。
- 不删除旧标签和旧 Release；需要撤回时新增说明，而不是改写历史。
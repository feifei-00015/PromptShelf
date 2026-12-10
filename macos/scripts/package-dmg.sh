#!/bin/zsh
set -euo pipefail

# 打包 macOS 安装包（DMG）。
# 用法：./scripts/package-dmg.sh [--skip-build]
# 产物：build/release/PromptShelf-<版本>.dmg

cd "${0:A:h}/.."

SKIP_BUILD=0
if [[ "${1:-}" == "--skip-build" ]]; then
    SKIP_BUILD=1
fi

if [[ $SKIP_BUILD -eq 0 ]]; then
    # 安装包默认出通用二进制，Intel 机器也能直接打开。
    ./scripts/build-app.sh --universal >/dev/null
fi

APP="$PWD/build/PromptShelf.app"
[[ -d "$APP" ]] || { echo "找不到 $APP，先运行 scripts/build-app.sh" >&2; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")
RELEASE="$PWD/build/release"
STAGE="$RELEASE/stage"
DMG="$RELEASE/PromptShelf-$VERSION.dmg"

rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

cat > "$STAGE/安装说明.txt" <<'TXT'
PromptShelf 安装说明

1. 把左边的 PromptShelf 拖到右边的「应用程序」文件夹。
2. 第一次打开如果被系统拦下，右键点图标选「打开」，或者到
   系统设置 → 隐私与安全性，点「仍要打开」。
   这条提示只会在第一次出现。
3. 应用不需要账号；同步功能只读写你选择的共享文件夹。

这个版本没有经过 Apple 公证（没有开发者签名证书），所以系统会提示
「无法验证开发者」。如果你信任来源，可以在终端里去掉隔离标记：

    xattr -dr com.apple.quarantine /Applications/PromptShelf.app

数据保存在 ~/Library/Application Support/PromptShelf/prompts.sqlite，
删除应用不会自动删除这份数据。
TXT

rm -f "$DMG"
hdiutil create \
    -volname "PromptShelf $VERSION" \
    -srcfolder "$STAGE" \
    -fs HFS+ \
    -format UDZO \
    -imagekey zlib-level=9 \
    -ov \
    "$DMG" >/dev/null

# 直接双击分发时，DMG 本身也做一次临时代码签名，避免「已损坏」提示。
codesign --force --sign - "$DMG" >/dev/null 2>&1 || true

rm -rf "$STAGE"

SIZE=$(du -h "$DMG" | cut -f1)
HASH=$(LC_ALL=C shasum -a 256 "$DMG" | cut -d' ' -f1)
echo "版本：$VERSION ($BUILD)"
echo "安装包：$DMG（$SIZE）"
echo "SHA-256：$HASH"

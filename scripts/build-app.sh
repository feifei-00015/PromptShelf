#!/bin/zsh
set -euo pipefail

# 构建 build/PromptShelf.app。
# 用法：
#   ./scripts/build-app.sh              只编译当前架构（开发时最快）
#   ./scripts/build-app.sh --universal  同时编译 arm64 与 x86_64，生成通用二进制（打包用）

cd "${0:A:h}/.."
mkdir -p build/vfs build/module-cache

UNIVERSAL=0
if [[ "${1:-}" == "--universal" ]]; then
    UNIVERSAL=1
fi

# 翻译表由 strings.json 生成，避免两份内容不同步。仓库里同时提交了生成结果，
# 没有 python3 时仍可使用现有 .strings 构建。
if command -v python3 >/dev/null 2>&1; then
    python3 scripts/sync-strings.py >/dev/null
else
    echo "warning: python3 not found; using checked-in Localizable.strings" >&2
fi

APP="$PWD/build/PromptShelf.app"
STRAY=/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap
FLAGS=(-O)

# Some Command Line Tools installs ship a duplicate SwiftBridging module map.
# Mask that file only for this build; do not change the system installation.
if [[ -f "$STRAY" ]]; then
    : > build/vfs/empty.modulemap
    printf '{ "version": 0, "case-sensitive": "false", "roots": [ { "type": "file", "name": "%s", "external-contents": "%s/build/vfs/empty.modulemap" } ] }\n' "$STRAY" "$PWD" > build/vfs/overlay.yaml
    FLAGS+=(-vfsoverlay build/vfs/overlay.yaml -Xcc -ivfsoverlay -Xcc build/vfs/overlay.yaml)
fi

SOURCES=("${(@f)$(find Sources -name '*.swift' | sort)}")
mkdir -p "$APP/Contents/MacOS"

compile() {
    local arch=$1 output=$2
    xcrun swiftc "${FLAGS[@]}" -target "$arch-apple-macos14.0" \
        -module-cache-path "$PWD/build/module-cache" \
        -parse-as-library "${SOURCES[@]}" -o "$output"
}

if [[ $UNIVERSAL -eq 1 ]]; then
    compile arm64 build/.PromptShelf-arm64
    compile x86_64 build/.PromptShelf-x86_64
    lipo -create build/.PromptShelf-arm64 build/.PromptShelf-x86_64 \
        -output "$APP/Contents/MacOS/PromptShelf"
    rm -f build/.PromptShelf-arm64 build/.PromptShelf-x86_64
else
    compile "$(uname -m)" "$APP/Contents/MacOS/PromptShelf"
fi

cp Resources/Info.plist "$APP/Contents/Info.plist"
RESOURCES="$APP/Contents/Resources"
mkdir -p "$RESOURCES"
for lproj in Resources/Localization/*.lproj; do
    cp -R "$lproj" "$RESOURCES/"
done
if [[ -f Resources/PromptShelf.icns ]]; then
    cp Resources/PromptShelf.icns "$RESOURCES/"
else
    echo "warning: Resources/PromptShelf.icns 不存在，图标会被系统用默认样式；运行 scripts/make-icon.py 生成" >&2
fi
cp Resources/Sync*.png "$RESOURCES/"
codesign --force --sign - "$APP" >/dev/null
echo "$APP"

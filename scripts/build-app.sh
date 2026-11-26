#!/bin/zsh
set -euo pipefail

cd "${0:A:h}/.."
mkdir -p build/vfs build/module-cache
APP="$PWD/build/PromptShelf.app"
STRAY=/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap
FLAGS=(-O -target "$(uname -m)-apple-macos14.0")

# Some Command Line Tools installs ship a duplicate SwiftBridging module map.
# Mask that file only for this build; do not change the system installation.
if [[ -f "$STRAY" ]]; then
    : > build/vfs/empty.modulemap
    printf '{ "version": 0, "case-sensitive": "false", "roots": [ { "type": "file", "name": "%s", "external-contents": "%s/build/vfs/empty.modulemap" } ] }\n' "$STRAY" "$PWD" > build/vfs/overlay.yaml
    FLAGS+=(-vfsoverlay build/vfs/overlay.yaml -Xcc -ivfsoverlay -Xcc build/vfs/overlay.yaml)
fi

SOURCES=("${(@f)$(find Sources -name '*.swift' | sort)}")
mkdir -p "$APP/Contents/MacOS"
xcrun swiftc "${FLAGS[@]}" -module-cache-path "$PWD/build/module-cache" -parse-as-library "${SOURCES[@]}" -o "$APP/Contents/MacOS/PromptShelf"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" >/dev/null
echo "$APP"
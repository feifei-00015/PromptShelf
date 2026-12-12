#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p build/vfs build/module-cache
if command -v python3 >/dev/null 2>&1; then
    python3 scripts/check-localization.py
else
    echo "warning: python3 not found; skipped localization check" >&2
fi
STRAY=/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap
FLAGS=(-target "$(uname -m)-apple-macos14.0")
if [[ -f "$STRAY" ]]; then
    : > build/vfs/empty.modulemap
    printf '{ "version": 0, "case-sensitive": "false", "roots": [ { "type": "file", "name": "%s", "external-contents": "%s/build/vfs/empty.modulemap" } ] }\n' "$STRAY" "$PWD" > build/vfs/overlay.yaml
    FLAGS+=(-vfsoverlay build/vfs/overlay.yaml -Xcc -ivfsoverlay -Xcc build/vfs/overlay.yaml)
fi
# 测试只编译 Core：规则与持久化不得依赖 SwiftUI/AppKit。
SOURCES=("${(@f)$(find Sources/Core -name '*.swift' | sort)}")
xcrun swiftc "${FLAGS[@]}" -module-cache-path "$PWD/build/module-cache" "${SOURCES[@]}" Tests/main.swift -o build/store-tests
build/store-tests
./scripts/test-mailbox-default.sh
# 视图模型交互测试（不渲染界面）
./scripts/test-viewmodel.sh

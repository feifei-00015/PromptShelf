#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p build/vfs build/module-cache
STRAY=/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap
FLAGS=(-target "$(uname -m)-apple-macos14.0")
if [[ -f "$STRAY" ]]; then
    : > build/vfs/empty.modulemap
    printf '{ "version": 0, "case-sensitive": "false", "roots": [ { "type": "file", "name": "%s", "external-contents": "%s/build/vfs/empty.modulemap" } ] }\n' "$STRAY" "$PWD" > build/vfs/overlay.yaml
    FLAGS+=(-vfsoverlay build/vfs/overlay.yaml -Xcc -ivfsoverlay -Xcc build/vfs/overlay.yaml)
fi
# 视图模型测试不渲染界面，但需要编译 UI 层（排除带 @main 的启动文件）。
SOURCES=($(find Sources/Core -name '*.swift' | sort) $(find Sources/UI -name '*.swift' ! -name 'PromptShelfApp.swift' | sort))
xcrun swiftc "${FLAGS[@]}" -module-cache-path "$PWD/build/module-cache" "${SOURCES[@]}" Tests/ViewState/main.swift -o build/viewmodel-tests
build/viewmodel-tests
#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p build/vfs
STRAY=/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap
FLAGS=(-target "$(uname -m)-apple-macos14.0")
if [[ -f "$STRAY" ]]; then
    : > build/vfs/empty.modulemap
    printf '{ "version": 0, "case-sensitive": "false", "roots": [ { "type": "file", "name": "%s", "external-contents": "%s/build/vfs/empty.modulemap" } ] }\n' "$STRAY" "$PWD" > build/vfs/overlay.yaml
    FLAGS+=(-vfsoverlay build/vfs/overlay.yaml -Xcc -ivfsoverlay -Xcc build/vfs/overlay.yaml)
fi
xcrun swiftc "${FLAGS[@]}" Sources/PromptStore.swift Sources/Versioning.swift Sources/Workbench.swift Tests/main.swift -o build/store-tests
build/store-tests

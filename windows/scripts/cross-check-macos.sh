#!/bin/bash
# Verifies that a v11 database can move Go -> macOS -> Go -> macOS without
# losing history, placeholder styles, workbench grouping or quick-ball slots.
# Run from anywhere on macOS with the macOS Swift toolchain installed.
set -euo pipefail

WINDOWS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$(cd "$WINDOWS_DIR/.." && pwd)"
MACOS_DIR="$ROOT/macos"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/promptshelf-cross.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
cd "$WINDOWS_DIR"

echo "== Go creates v11 fixture =="
go run ./cmd/psfixture create "$TMP/cross.sqlite"

echo "== macOS opens it and commits =="
mkdir -p "$MACOS_DIR/build/vfs" "$MACOS_DIR/build/module-cache"
FLAGS=(-target "$(uname -m)-apple-macos14.0")
STRAY=/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap
if [[ -f "$STRAY" ]]; then
  : > "$MACOS_DIR/build/vfs/empty.modulemap"
  printf '{ "version": 0, "case-sensitive": "false", "roots": [ { "type": "file", "name": "%s", "external-contents": "%s/build/vfs/empty.modulemap" } ] }\n' \
    "$STRAY" "$MACOS_DIR" > "$MACOS_DIR/build/vfs/overlay.yaml"
  FLAGS+=(-vfsoverlay "$MACOS_DIR/build/vfs/overlay.yaml" -Xcc -ivfsoverlay -Xcc "$MACOS_DIR/build/vfs/overlay.yaml")
fi
SOURCES=($(find "$MACOS_DIR/Sources/Core" -name '*.swift' | sort))
xcrun swiftc "${FLAGS[@]}" -module-cache-path "$MACOS_DIR/build/module-cache" \
  "${SOURCES[@]}" "$WINDOWS_DIR/scripts/macos-check/main.swift" -o "$TMP/macos-check"
"$TMP/macos-check" "$TMP/cross.sqlite" commit | tee "$TMP/mac-commit.txt"
grep -q "MAC integrity ok" "$TMP/mac-commit.txt"
grep -q "MAC foreign_key_check 0" "$TMP/mac-commit.txt"
grep -q "MAC committed" "$TMP/mac-commit.txt"

echo "== Go reopens the macOS edit and commits =="
go run ./cmd/psfixture report "$TMP/cross.sqlite"
go run ./cmd/psfixture edit "$TMP/cross.sqlite" | tee "$TMP/go-edit.txt"
grep -q "integrity ok" "$TMP/go-edit.txt"
grep -q "foreign_key_check 0" "$TMP/go-edit.txt"
grep -q "windows_committed" "$TMP/go-edit.txt"

echo "== macOS reopens the Go edit =="
"$TMP/macos-check" "$TMP/cross.sqlite" read | tee "$TMP/mac-final.txt"
grep -q "MAC integrity ok" "$TMP/mac-final.txt"

echo "== Shared workbench / quick ball / placeholder JSON =="
go run ./cmd/psfixture json "$TMP/cross.sqlite" > "$TMP/go-json.txt"
grep -q "workbench_cards 2 groups 1" "$TMP/go-json.txt"
"$TMP/macos-check" "$TMP/cross.sqlite" json | tee "$TMP/mac-json.txt"
grep -q "MAC workbench_cards 2 groups 1" "$TMP/mac-json.txt"
grep -q "MAC styled_plain 访问网页网址与😀" "$TMP/mac-json.txt"
grep -q "MAC quickball_slots 1 ⌃⌥Q" "$TMP/mac-json.txt"

echo "cross-platform check passed"

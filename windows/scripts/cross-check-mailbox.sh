#!/bin/bash
set -euo pipefail

WINDOWS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$(cd "$WINDOWS_DIR/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/promptshelf-mailbox.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

cd "$ROOT/macos"
./scripts/test.sh
cd "$WINDOWS_DIR"

mkdir -p "$TMP/go-to-mac" "$TMP/mac-to-go"
PROMPTSHELF_MAILBOX_CROSS_ROOT="$TMP/go-to-mac" PROMPTSHELF_MAILBOX_CROSS_MODE=go-send \
  go test ./internal/store -run '^TestMailboxCrossProtocol$' -count=1
PROMPTSHELF_MAILBOX_CROSS_ROOT="$TMP/go-to-mac" PROMPTSHELF_MAILBOX_CROSS_MODE=swift-receive \
  "$ROOT/macos/build/store-tests"
PROMPTSHELF_MAILBOX_CROSS_ROOT="$TMP/go-to-mac" PROMPTSHELF_MAILBOX_CROSS_MODE=go-ack \
  go test ./internal/store -run '^TestMailboxCrossProtocol$' -count=1

PROMPTSHELF_MAILBOX_CROSS_ROOT="$TMP/mac-to-go" PROMPTSHELF_MAILBOX_CROSS_MODE=swift-send \
  "$ROOT/macos/build/store-tests"
PROMPTSHELF_MAILBOX_CROSS_ROOT="$TMP/mac-to-go" PROMPTSHELF_MAILBOX_CROSS_MODE=go-receive \
  go test ./internal/store -run '^TestMailboxCrossProtocol$' -count=1
PROMPTSHELF_MAILBOX_CROSS_ROOT="$TMP/mac-to-go" PROMPTSHELF_MAILBOX_CROSS_MODE=swift-ack \
  "$ROOT/macos/build/store-tests"

echo 'Cross-platform mailbox check passed'

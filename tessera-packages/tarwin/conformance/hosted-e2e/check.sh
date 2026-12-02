#!/bin/sh
# Host controls and kernel/task preflight. A guest I/O result is never inferred.
set -eu
cd "$(dirname "$0")"
task=../../tarwin-task
nicecmd=$(command -v nice 2>/dev/null || true)
if [ -z "$nicecmd" ]; then
  echo "nice is required for shared build machines" >&2
  exit 2
fi
"$nicecmd" -n 10 swift test -j 2 --filter HostedIOChecksTests
"$nicecmd" -n 10 swift build -j 2 --package-path "$task" --product tarwin-task
host="$("$nicecmd" -n 10 swift build --package-path "$task" --show-bin-path)/tarwin-task"
runner="$("$nicecmd" -n 10 swift build --show-bin-path)/hosted-io-e2e"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
"$nicecmd" -n 10 swift ../../trfs/tests/fixtures/make-system-image.swift "$tmp"
"$runner" preflight "$host" "$tmp/system.trfs"
# H1 permits data-only boot with an absent system volume. This check does not.
if "$runner" preflight "$host" "$tmp/absent.trfs" >"$tmp/missing" 2>&1; then
  echo "preflight accepted a missing system image" >&2
  exit 1
fi
grep -Fx 'preflight failed: didNotBoot' "$tmp/missing"
dd if=/dev/zero of="$tmp/system.trfs" bs=4096 count=2 conv=notrunc 2>/dev/null
if "$runner" preflight "$host" "$tmp/system.trfs" >"$tmp/damaged" 2>&1; then
  echo "preflight accepted damaged anchors" >&2
  exit 1
fi
grep -Fx 'preflight failed: measure' "$tmp/damaged"

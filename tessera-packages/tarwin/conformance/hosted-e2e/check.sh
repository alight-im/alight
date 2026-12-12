#!/bin/sh
# Host controls and kernel/task preflight. A guest I/O result is never inferred.
set -eu
if [ "${TARWIN_HOSTED_IO_CHECK_NICED:-}" != 1 ]; then
  command -v nice >/dev/null 2>&1 || {
    echo "nice is required for shared build machines" >&2
    exit 2
  }
  TARWIN_HOSTED_IO_CHECK_NICED=1
  export TARWIN_HOSTED_IO_CHECK_NICED
  exec nice -n 10 sh "$0" "$@"
fi
cd "$(dirname "$0")"
task=../../tarwin-task
. ../swiftq.sh
tarwin_conformance_compile swift test -j 2 --filter HostedIOChecksTests
tarwin_conformance_compile swift build -j 2 --package-path "$task" --product tarwin-task
tarwin_conformance_compile swift build -j 2 --product hosted-io-e2e
host="$(tarwin_conformance_compile swift build --package-path "$task" --show-bin-path)/tarwin-task"
runner="$(tarwin_conformance_compile swift build --show-bin-path)/hosted-io-e2e"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
tarwin_conformance_compile swift ../../trfs/tests/fixtures/make-system-image.swift "$tmp"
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
echo "hosted I/O preflight: kernel boot, media exclusion with independent-image control, warm remount, damaged-data refusal, task lifecycle and image refusal passed"

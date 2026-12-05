#!/bin/sh
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/swiftq.sh"
nicecmd=$(command -v nice 2>/dev/null || true)
if [ -z "$nicecmd" ]; then
  echo "nice is required for shared build machines" >&2
  exit 2
fi
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
trap 'exit 1' INT TERM
tarwin_conformance_swiftq swift build -j 2 --package-path "$here/metal-integration" --scratch-path "$build" --product metal-present-check
METAL_CHECK=$(tarwin_conformance_swiftq swift build --package-path "$here/metal-integration" --scratch-path "$build" --show-bin-path)/metal-present-check
export METAL_CHECK
for target in arm rv64 x64; do
  printf 'QEMU debug guest: %s\n' "$target"
  tarwin_conformance_swiftq "$nicecmd" -n 10 sh "$here/../tarwin-hv/tests/StageTwoHarness/run.sh" "$target" metal
done

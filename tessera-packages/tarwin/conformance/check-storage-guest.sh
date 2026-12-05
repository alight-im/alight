#!/bin/sh
# A read-only virtual disk, not a controller or physical-device test.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/swiftq.sh"
runner=$(CDPATH= cd -- "$here/../tarwin-hv/tests/StageTwoHarness" && pwd)/run.sh
nicecmd=$(command -v nice 2>/dev/null || true)
if [ -z "$nicecmd" ]; then
  echo "nice is required for shared build machines" >&2
  exit 2
fi
for isa in arm x64 rv64; do
  for fault in none payload; do
    echo "$isa read-only virtual disk: $fault"
    STORAGE_FAULT=$fault tarwin_conformance_swiftq "$nicecmd" -n 10 sh "$runner" "$isa" storage
  done
done

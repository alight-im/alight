#!/bin/sh
# A read-only virtual disk, not a controller or physical-device test.
set -eu
runner=$(CDPATH= cd -- "$(dirname -- "$0")/../tarwin-hv/tests/StageTwoHarness" && pwd)/run.sh
nicecmd=$(command -v nice 2>/dev/null || true)
if [ -z "$nicecmd" ]; then
  echo "nice is required for shared build machines" >&2
  exit 2
fi
for isa in arm x64 rv64; do
  for fault in none payload; do
    echo "$isa read-only virtual disk: $fault"
    STORAGE_FAULT=$fault "$nicecmd" -n 10 sh "$runner" "$isa" storage
  done
done

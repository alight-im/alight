#!/bin/sh
# Fails on the first missing or failed emulator diagnostic. No reference
# inventory or release receipts are produced by emulator diagnostics.
set -eu
hv=$(CDPATH= cd -- "$(dirname -- "$0")/../tarwin-hv" && pwd)
nicecmd=$(command -v nice 2>/dev/null || true)
if [ -z "$nicecmd" ]; then
    echo "nice is required for shared build machines" >&2
    exit 2
fi
for target in arm x64 rv64; do
    "$nicecmd" -n 10 sh "$hv/tests/StageTwoHarness/run.sh" "$target"
    "$nicecmd" -n 10 sh "$hv/tests/StageTwoHarness/run.sh" "$target" kernel
    if [ "$target" != x64 ]; then "$nicecmd" -n 10 sh "$hv/tests/StageTwoHarness/run.sh" "$target" irq; fi
done
"$nicecmd" -n 10 sh "$hv/tests/VMXStageTwoProbe/bochs.sh"

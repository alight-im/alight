#!/bin/sh
# Fails on the first missing or failed emulator diagnostic. No reference
# inventory or release receipts are produced by emulator diagnostics.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/swiftq.sh"
hv=$(CDPATH= cd -- "$here/../tarwin-hv" && pwd)
nicecmd=$(command -v nice 2>/dev/null || true)
if [ -z "$nicecmd" ]; then
    echo "nice is required for shared build machines" >&2
    exit 2
fi
for target in arm x64 rv64; do
    tarwin_conformance_swiftq "$nicecmd" -n 10 sh "$here/../tarwin-hv/tests/StageTwoHarness/run.sh" "$target"
    tarwin_conformance_swiftq "$nicecmd" -n 10 sh "$here/../tarwin-hv/tests/StageTwoHarness/run.sh" "$target" kernel
    if [ "$target" != x64 ]; then tarwin_conformance_swiftq "$nicecmd" -n 10 sh "$here/../tarwin-hv/tests/StageTwoHarness/run.sh" "$target" irq; fi
done
tarwin_conformance_swiftq "$nicecmd" -n 10 sh "$hv/tests/VMXStageTwoProbe/bochs.sh"

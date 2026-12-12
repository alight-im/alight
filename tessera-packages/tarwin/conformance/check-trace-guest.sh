#!/bin/sh
# Boot the conformance guest on aarch64, x64 and rv64 under QEMU with a plan of
# its on-target Trace cases (§34.1, §28) and score every capture with the
# adapter's transcript parser and the controller's checkers
# (guest/run-plan.sh).
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec nice -n 10 sh "$here/guest/run-plan.sh" "trace guest" \
    trace.log-filter-ring trace.counters-ownership trace.per-cpu-events \
    trace.user-ring trace.monotonic trace.counter-callchains trace.crash-report

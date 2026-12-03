#!/bin/sh
# Run the §12.9 preemption-off bound case on the conformance guest: every
# accepted architecture composes a processor's run queue and timer queue
# behind kcore's locks over the scheduler's accounted interrupt mask, drives
# them through creation, dispatch, block, wake-up, reclassification, timer
# delivery and exit, and requires that no preemption-off window the
# scheduler's monitor closed is longer than 20 microseconds.
#
# The windows are measured on the machine's clock, so the machine has to
# keep time the way a processor does. An emulator that shares host threads
# among its processors, or a host that takes a virtual processor away
# mid-window, measures the host's scheduler instead. This check therefore
# runs one processor with QEMU's instruction counter as the clock, one
# nanosecond per instruction executed: deterministic, independent of host
# load, and a ceiling on path length rather than a reference-device timing.
# Contended windows need processors that really run at once; set
# TARWIN_PREEMPTION_REAL_TIME=1 on a quiet host to run every processor on
# the host's clock instead.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if [ -z "${TARWIN_PREEMPTION_REAL_TIME:-}" ]; then
    TARWIN_QEMU_SMP=1
    TARWIN_QEMU_X64_ACCEL=tcg
    TARWIN_QEMU_HARDWARE="${TARWIN_QEMU_HARDWARE:-} -icount shift=0,align=off,sleep=off"
    export TARWIN_QEMU_SMP TARWIN_QEMU_X64_ACCEL TARWIN_QEMU_HARDWARE
fi
exec nice -n 10 sh "$here/guest/run-plan.sh" "preemption guest" sched.preemption-critical-section

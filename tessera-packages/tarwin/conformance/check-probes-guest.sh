#!/bin/sh
# Boot the conformance guest on aarch64, x64 and rv64 under QEMU with a plan of
# its on-target Probes cases (§34.1) and score every capture with the
# adapter's transcript parser and the controller's checkers
# (guest/run-plan.sh).
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec nice -n 10 sh "$here/guest/run-plan.sh" "probes guest" \
    probes.verifier-positive probes.verifier-negative probes.hooks probes.overhead \
    probes.signed-native probes.resource probes.maps-and-rings probes.helper-isolation \
    probes.hook.tracepoint probes.hook.function probes.hook.scheduler probes.hook.syscall \
    probes.hook.block-file probes.hook.packet probes.hook.endpoint probes.hook.audit

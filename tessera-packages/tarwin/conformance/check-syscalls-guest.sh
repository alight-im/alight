#!/bin/sh
# usage: check-syscalls-guest.sh [--record]
#
# Boot the conformance guest on aarch64, x64 and rv64 under QEMU with a plan of
# its on-target cases of the §34.1 System calls suite and score the captures
# against syscall-boundary.tsv (guest/run-plan.sh, the scoring test
# guestSyscallCoverageMatchesTheRecordedBoundary). Every call of the train is
# entered through the kernel's dispatcher with valid arguments and with
# invalid ones. The suite's verdict stays FAIL while calls are not composed
# into the image; this check fails when a recorded call stops reaching its
# outcome, when a composed call misbehaves, or when the record is out of date.
# --record rewrites the record from what the machines did.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
record=0
if [ "${1:-}" = --record ]; then record=1; fi
TARWIN_GUEST_SCORING=guestSyscallCoverageMatchesTheRecordedBoundary \
TARWIN_GUEST_SYSCALL_BOUNDARY="$here/syscall-boundary.tsv" \
TARWIN_GUEST_SYSCALL_RECORD=$record \
    exec nice -n 10 sh "$here/guest/run-plan.sh" "system calls guest" \
    syscall.valid-index syscall.invalid-index

#!/bin/sh
# Boot the conformance guest on aarch64, x64 and rv64 under QEMU with a plan of
# its on-target Allocator cases (§34.1) and score every capture with the
# adapter's transcript parser and the controller's checkers
# (guest/run-plan.sh).
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec nice -n 10 sh "$here/guest/run-plan.sh" "allocator guest" \
    allocator.type-isolation allocator.zero-tag-quarantine allocator.failure

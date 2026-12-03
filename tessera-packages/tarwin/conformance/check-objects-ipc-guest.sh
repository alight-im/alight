#!/bin/sh
# Boot the conformance guest on aarch64, x64 and rv64 under QEMU with a plan of
# its on-target Objects and IPC cases (§34.1) and score every capture with the
# adapter's transcript parser and the controller's checkers, including the
# strict object-population coverage checker (guest/run-plan.sh).
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec nice -n 10 sh "$here/guest/run-plan.sh" "objects and ipc guest" \
    objects.types-rights-signals objects.handle-lifetime \
    ipc.channel ipc.port ipc.ring ipc.call ipc.cancel ipc.peer-death

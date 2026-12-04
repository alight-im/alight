#!/bin/bash
# Stands in for the QEMU binary of another package's runner (their `QEMU`
# variable) so that a machine they start can be observed and ended: every run
# that boots a machine gets a human monitor on the UNIX socket
# `TARWIN_E2E_MONITOR`. A run that only dumps the machine's device tree is
# passed through to `TARWIN_E2E_QEMU` unchanged.
set -euo pipefail
qemu=${TARWIN_E2E_QEMU:?set TARWIN_E2E_QEMU to the QEMU binary}
for argument in "$@"; do
    [[ $argument == *dumpdtb=* ]] && exec "$qemu" "$@"
done
acceleration=()
if [[ -n ${TARWIN_E2E_ACCEL:-} ]]; then
    acceleration=(-accel "$TARWIN_E2E_ACCEL")
fi
exec "$qemu" "${acceleration[@]}" "$@" -monitor "unix:${TARWIN_E2E_MONITOR:?set TARWIN_E2E_MONITOR},server=on,wait=off"

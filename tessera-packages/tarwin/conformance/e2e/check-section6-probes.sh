#!/bin/sh
# Run the section 6 validation matrix's soft-reboot,recovery,cpu-bringup rows as one host-suite
# entry: the section 6.4 soft-reboot probe, the section 6.5 recovery boot-set
# probe and the section 6.7 CPU bring-up probes under QEMU. validate-section6.sh
# snapshots the tree once, boots every selected row and records passed,
# failed, no-verdict or implementation-boundary in the row report; its exit
# status is the host-suite verdict. Composition rows are separate entries.
#
#   check-section6-*.sh <work directory>   (run by tarwin-host-suites)
#
# TARWIN_E2E_TOOLS may name a persistent tool cache so a rerun does not
# recompile the evaluator, boot sets and probe kernels it can reuse.
set -eu
if [ "${TARWIN_SECTION6_ENTRY_NICED:-}" != 1 ]; then
    command -v nice >/dev/null 2>&1 || {
        echo "$0: nice is required for shared build machines" >&2
        exit 2
    }
    TARWIN_SECTION6_ENTRY_NICED=1
    export TARWIN_SECTION6_ENTRY_NICED
    exec nice -n 10 sh "$0" "$@"
fi
work=${1:?usage: $0 <work directory>}
# The booted rows bound every machine with the timeout command; without it
# no row can run, which is missing harness evidence rather than a failure.
command -v timeout >/dev/null 2>&1 || { echo "$0: timeout is required" >&2; exit 2; }
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec bash "$here/validate-section6.sh" "$work" --only=soft-reboot,recovery,cpu-bringup

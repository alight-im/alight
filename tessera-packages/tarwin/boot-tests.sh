#!/bin/bash
# Boot-chain integration: the specification section 6 validation matrix of
# the boot tree on one snapshot — kernel and signed-W0 composition artifact
# checks, the boundary boots of the chain under QEMU, boot-configuration
# admission, firmware handoff, slot scenarios, the soft-reboot and recovery
# probes and the CPU bring-up probes.
#
#   boot-tests.sh [--keep] [--print-plan] [--only=<area>[,<area>...]] [aarch64|x64|rv64]...
#
# With no argument the whole matrix runs on all three architectures. Areas
# are those of conformance/e2e/validate-section6.sh: composition, boot-chain,
# boot-config, handoff, slots, soft-reboot, recovery and cpu-bringup.
# `--print-plan` lists the matrix entries the selection names without running
# anything. The report is <work>/section6-validation.tsv, one row per entry
# with `passed`, `failed`, `no-verdict` or `implementation-boundary` as its
# result; every row is printed here when the matrix finishes.
#
# The work directory is temporary and removed at exit. `--keep` keeps it and
# prints its path; TARWIN_BOOT_TESTS_WORK names the work directory outright
# and is always kept. TARWIN_E2E_TOOLS, TARWIN_E2E_SECONDS and the rest of
# the end-to-end harness's environment apply unchanged. A boot that stops
# anywhere but its recorded boundary is a failure; a chain the tree cannot
# yet build or boot is the ledger's recorded implementation boundary, and a
# run a missing tool or emulator prevents is missing harness evidence — the
# script exits 1 on the first, 2 on the last.
set -euo pipefail

root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
usage="usage: boot-tests.sh [--keep] [--print-plan] [--only=<area>[,<area>...]] [aarch64|x64|rv64]..."

keep=0
forward=()
for argument in "$@"; do
    case "$argument" in
        --keep) keep=1;;
        --print-plan|--only=*|aarch64|x64|rv64) forward+=("$argument");;
        *) echo "$usage" >&2; exit 2;;
    esac
done

owned=0
work=${TARWIN_BOOT_TESTS_WORK:-}
if [[ -z $work ]]; then
    work=$(mktemp -d "${TMPDIR:-/tmp}/tarwin-boot-tests.XXXXXX")
    owned=1
fi
mkdir -p "$work"
if ((owned == 1 && keep == 0)); then
    trap 'rm -rf "$work"' EXIT HUP INT TERM
fi

code=0
# The empty-array expansion is guarded for bash 3.2, which `set -u` trips on.
bash "$root/conformance/e2e/validate-section6.sh" "$work" ${forward[@]+"${forward[@]}"} || code=$?

report=$work/section6-validation.tsv
if [[ -f $report ]]; then
    while IFS=$'\t' read -r area chain arch result detail; do
        [[ $area != \#* ]] || continue
        printf '%s\t%s\t%s\t%s\n' "$area/$chain" "$arch" "$result" "$detail"
    done < "$report"
fi
if ((keep == 1)) || [[ -n ${TARWIN_BOOT_TESTS_WORK:-} ]]; then
    echo "boot-tests: work directory kept at $work"
fi
exit "$code"

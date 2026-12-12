#!/bin/bash
# Check the composed-kernel artifact facts recorded in boundaries.tsv without
# starting QEMU:
#
#   check-composition-boundaries.sh <work directory> [aarch64|x64|rv64]...
#
# For each architecture the base composition and its six probe variants are
# composed with the tree's own composition. The evaluator then checks every
# direct-kernel ledger entry whose whole artifact fact that is. This never
# advances a boundary: when a composition that was unbuildable now builds,
# the check fails until the kernel is booted under QEMU and the new boundary
# is recorded in the same change.
#
# The evaluator's machine-readable verdict rows are written to
# composition-validation.tsv in the work directory. Exit 0 when the artifact
# facts agree, 1 when they contradict the ledger, 2 when the compiler, tools
# or tree prevented a verdict.
set -euo pipefail

# Every compose and evaluation is a child of this script, so lowering the
# script's own priority lowers all of them on a shared build machine.
if [ "${TARWIN_COMPOSITION_CHECK_NICED:-}" != 1 ]; then
    if ! command -v nice >/dev/null 2>&1; then
        echo "check-composition-boundaries.sh: nice is required" >&2
        exit 2
    fi
    export TARWIN_COMPOSITION_CHECK_NICED=1
    exec nice -n 10 bash "$0" "$@"
fi

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
usage="usage: check-composition-boundaries.sh <work directory> [aarch64|x64|rv64]..."
output=${1:?$usage}
shift || true
architectures=()
for argument in "$@"; do
    case "$argument" in
        aarch64|x64|rv64) architectures+=("$argument");;
        *) echo "$usage" >&2; exit 2;;
    esac
done
[[ ${#architectures[@]} -gt 0 ]] || architectures=(aarch64 x64 rv64)
mkdir -p "$output"
output=$(CDPATH= cd -- "$output" && pwd)
. "$here/toolchain.sh"

# Compose from one state of the tree, as the boot run does.
snapshot_scenario_exec check-composition-boundaries.sh "$output" "$output" "${architectures[@]}"

tools=${TARWIN_E2E_TOOLS:-$output/tools}
kernel=$tools/kernel
mkdir -p "$kernel" "$tools"

echo "building the evaluator"
tarwin_conformance_compile swift build -j 2 -c release --package-path "$here" --scratch-path "$tools/evaluator" \
    --product tarwin-boot-e2e >"$output/host-build.log" 2>&1 \
    || { cat "$output/host-build.log" >&2; exit 2; }
evaluator=$(tarwin_conformance_compile swift build -j 2 -c release --package-path "$here" --scratch-path "$tools/evaluator" --show-bin-path)/tarwin-boot-e2e

# Configuration, compose-kernel.sh variant. `panic-probe` composes the
# variant named `probe`; the empty variant is the base composition.
pairs=(
    "staged-kernel:"
    "preempt-probe:preempt"
    "panic-probe:probe"
    "observe-probe:observe"
    "guard-probe:guard"
    "shootdown-probe:shootdown"
    "lockup-probe:lockup"
)
checks=()
for arch in "${architectures[@]}"; do
    for pair in "${pairs[@]}"; do
        configuration=${pair%%:*}
        variant=${pair#*:}
        echo "$arch $configuration: composing the kernel artifact"
        if [[ -n $variant ]]; then
            built=$(bash "$here/compose-kernel.sh" "$arch" "$kernel" "$tools" "$variant" \
                2>"$output/$arch-$configuration-compose.log")
        else
            built=$(bash "$here/compose-kernel.sh" "$arch" "$kernel" "$tools" \
                2>"$output/$arch-$configuration-compose.log")
        fi \
            || { cat "$output/$arch-$configuration-compose.log" >&2; echo "check-composition-boundaries.sh: no verdict for $arch $configuration" >&2; exit 2; }
        echo "$arch $configuration: $built"
        checks+=("$arch:$configuration:$built")
    done
done

"$evaluator" composition-check --report "$output/composition-validation.tsv" "$here/boundaries.tsv" "${checks[@]}"

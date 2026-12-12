#!/bin/bash
# Check the signed-W0 artifact facts recorded in boundaries.tsv without
# starting QEMU:
#
#   check-w0-boundaries.sh <work directory> [aarch64|x64|rv64]...
#
# For each architecture the signed W0 boot set is assembled with the tree's
# own producers. The evaluator then checks the signed-w0 ledger entry. This
# never advances a boundary: when an image that was unbuildable now assembles,
# the check fails until the boot is run under QEMU and the new boundary is
# recorded in the same change.
#
# The evaluator's machine-readable verdict rows are written to
# w0-validation.tsv in the work directory. Exit 0 when the artifact facts
# agree, 1 when they contradict the ledger, 2 when the compiler, OpenSSL,
# tools or tree prevented a verdict.
set -euo pipefail

# Every assembly and evaluation is a child of this script, so lowering the
# script's own priority lowers all of them on a shared build machine.
if [ "${TARWIN_W0_CHECK_NICED:-}" != 1 ]; then
    if ! command -v nice >/dev/null 2>&1; then
        echo "check-w0-boundaries.sh: nice is required" >&2
        exit 2
    fi
    export TARWIN_W0_CHECK_NICED=1
    exec nice -n 10 bash "$0" "$@"
fi

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
usage="usage: check-w0-boundaries.sh <work directory> [aarch64|x64|rv64]..."
output=${1:?$usage}
shift || true
architectures=()
need_openssl=0
for argument in "$@"; do
    case "$argument" in
        aarch64|x64) architectures+=("$argument"); need_openssl=1;;
        rv64) architectures+=("$argument");;
        *) echo "$usage" >&2; exit 2;;
    esac
done
if [[ ${#architectures[@]} == 0 ]]; then
    architectures=(aarch64 x64 rv64)
    need_openssl=1
fi
mkdir -p "$output"
output=$(CDPATH= cd -- "$output" && pwd)
. "$here/toolchain.sh"

# Assemble from one state of the tree, as the boot run does.
snapshot_scenario_exec check-w0-boundaries.sh "$output" "$output" "${architectures[@]}"

tools=${TARWIN_E2E_TOOLS:-$output/tools}
mkdir -p "$tools"

echo "building the evaluator"
tarwin_conformance_compile swift build -j 2 -c release --package-path "$here" --scratch-path "$tools/evaluator" \
    --product tarwin-boot-e2e >"$output/host-build.log" 2>&1 \
    || { cat "$output/host-build.log" >&2; exit 2; }
evaluator=$(tarwin_conformance_compile swift build -j 2 -c release --package-path "$here" --scratch-path "$tools/evaluator" --show-bin-path)/tarwin-boot-e2e

# A signer without ML-DSA-65 is a missing host requirement, not evidence that
# the tree's image producer is broken. rv64 needs no signer because the tree
# has no image producer for it at all, which is itself the recorded boundary.
if ((need_openssl == 1)); then
    openssl=$(command -v "${OPENSSL:-openssl}") \
        || { echo "check-w0-boundaries.sh: no openssl on PATH; set OPENSSL" >&2; exit 2; }
    probe=$output/openssl-mldsa65-probe.key
    if ! "$openssl" genpkey -algorithm ML-DSA-65 -out "$probe" >/dev/null 2>&1; then
        rm -f "$probe"
        echo "check-w0-boundaries.sh: $openssl cannot generate ML-DSA-65 keys; no artifact verdict" >&2
        exit 2
    fi
    rm -f "$probe"
fi

checks=()
for arch in "${architectures[@]}"; do
    echo "$arch signed-w0: assembling the signed W0 boot set"
    mkdir -p "$output/$arch-boot-set"
    code=0
    bash "$here/assemble-boot-set.sh" "$arch" "$output/$arch-boot-set" "$tools" \
        >"$output/$arch-boot-set.log" 2>&1 || code=$?
    case "$code" in
        0) outcome=builds;;
        1|3) outcome=unbuildable;;
        *)
            cat "$output/$arch-boot-set.log" >&2
            echo "check-w0-boundaries.sh: no verdict for $arch signed-w0" >&2
            exit 2
            ;;
    esac
    echo "$arch signed-w0: $outcome"
    checks+=("$arch:signed-w0:$outcome")
done

"$evaluator" w0-check --report "$output/w0-validation.tsv" "$here/boundaries.tsv" "${checks[@]}"

#!/bin/bash
# Run the section 6 end-to-end validations as one matrix on one snapshot of
# the tree: the bootless kernel and signed-W0 artifact checks, the boot-boundary
# boots of run.sh, tarboot's section 6.2/6.6 handoff scenarios, the section
# 6.3 configuration admission and slot scenarios, the soft-reboot probe of
# section 6.4 rule 3, the recovery boot-set probe of section 6.5 rule 4, and
# the architecture owners' CPU bring-up probes of section 6.7.
#
#   validate-section6.sh <work directory> [--print-plan] [--only=<area>[,<area>...]] [aarch64|x64|rv64]...
#
# Areas are `composition`, `boot-chain`, `boot-config`, `handoff`, `slots`, `soft-reboot`, `recovery` and `cpu-bringup`.
# With no architecture or area, everything the matrix names runs. The report is
# <work directory>/section6-validation.tsv: one row per matrix entry, with
# `passed`, `failed`, `no-verdict` or `implementation-boundary` as its
# result. A boundary row is the exact place the tree cannot yet run that
# validation; it is recorded rather than run. Exit status is 1 when a run
# contradicts its owner suite, 2 when tools, firmware or the tree prevented
# a verdict, and 0 otherwise.
set -euo pipefail

# Every compile, emulator and scenario is a child of this script, so lowering
# the script's own priority lowers all of them on a shared build machine.
if [ "${TARWIN_SECTION6_NICED:-}" != 1 ]; then
    if ! command -v nice >/dev/null 2>&1; then
        echo "validate-section6.sh: nice is required" >&2
        exit 2
    fi
    export TARWIN_SECTION6_NICED=1
    exec nice -n 10 bash "$0" "$@"
fi

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
usage="usage: validate-section6.sh <work directory> [--print-plan] [--only=<area>[,<area>...]] [aarch64|x64|rv64]..."
if (($# == 0)); then
    echo "$usage" >&2
    exit 2
fi
output=$1
shift
arguments=("$@")

print_plan=0
architectures=()
only=()
areas=(composition boot-chain boot-config handoff slots soft-reboot recovery cpu-bringup)
for argument in "${arguments[@]}"; do
    case "$argument" in
        --print-plan) print_plan=1;;
        --only=*)
            names=${argument#--only=}
            [[ -n $names ]] || { echo "validate-section6.sh: --only names no area" >&2; exit 2; }
            IFS=',' read -r -a named <<< "$names"
            for name in "${named[@]}"; do
                [[ " ${areas[*]} " == *" $name "* ]] \
                    || { echo "validate-section6.sh: unknown area $name" >&2; exit 2; }
                only+=("$name")
            done;;
        aarch64|x64|rv64) architectures+=("$argument");;
        *) echo "validate-section6.sh: unknown argument $argument" >&2; exit 2;;
    esac
done
[[ ${#architectures[@]} -gt 0 ]] || architectures=(aarch64 x64 rv64)

# The validation matrix. `run` entries execute their owner suite. `boundary`
# entries are the exact implementation boundary of a chain section 6 requires
# but the tree cannot yet build or boot; they are evidence records, not skips.
# There are no x64 SoC rows: section 6.2's raw payload chain is the SoC chain,
# while x64 machines validate the UEFI chain.
plan() {
    cat <<'MATRIX'
composition	kernel	aarch64	run	direct-kernel-artifacts
composition	kernel	x64	run	direct-kernel-artifacts
composition	kernel	rv64	run	direct-kernel-artifacts
composition	signed-w0	aarch64	run	signed-w0-artifacts
composition	signed-w0	x64	run	signed-w0-artifacts
composition	signed-w0	rv64	run	signed-w0-artifacts
boot-chain	qemu	aarch64	run	boundary-boots
boot-chain	qemu	x64	run	boundary-boots
boot-chain	qemu	rv64	run	boundary-boots
boot-config	soc	aarch64	run	tarboot-boot-path-test-kernel
boot-config	soc	rv64	run	tarboot-boot-path-test-kernel
boot-config	uefi	aarch64	run	tarboot-boot-path-test-kernel
boot-config	uefi	x64	run	tarboot-boot-path-test-kernel
boot-config	uefi	rv64	run	tarboot-boot-path-test-kernel
handoff	soc	aarch64	run	tarboot-boot-path-test-kernel
handoff	soc	rv64	run	tarboot-boot-path-test-kernel
handoff	uefi	aarch64	run	tarboot-boot-path-test-kernel
handoff	uefi	x64	run	tarboot-boot-path-test-kernel
handoff	uefi	rv64	run	tarboot-boot-path-test-kernel
slots	soc	aarch64	run	tarboot-boot-path-test-kernel
slots	soc	rv64	run	tarboot-boot-path-test-kernel
slots	uefi	aarch64	run	tarboot-boot-path-test-kernel
slots	uefi	x64	run	tarboot-boot-path-test-kernel
slots	uefi	rv64	run	tarboot-boot-path-test-kernel
soft-reboot	probe	aarch64	run	probe-composition-not-production-chain
soft-reboot	probe	x64	run	probe-composition-not-production-chain
soft-reboot	probe	rv64	run	probe-composition-not-production-chain
recovery	soc	aarch64	run	recovery-boot-set-probe
recovery	soc	rv64	run	recovery-boot-set-probe
recovery	uefi	aarch64	boundary	recovery-boot-set-probe-has-no-uefi-chain
recovery	uefi	rv64	boundary	recovery-boot-set-probe-has-no-uefi-chain
recovery	uefi	x64	boundary	recovery-boot-set-probe-has-no-complete-x64-chain
cpu-bringup	probe	aarch64	run	secondary-entry-keys-controls-and-psci-stop
cpu-bringup	probe	x64	run	init-sipi-control-plane-not-production-trampoline
cpu-bringup	probe	rv64	run	hsm-secondary-entry-shadow-stack-and-stop
MATRIX
}

selected_area() {  # <area>
    [[ ${#only[@]} == 0 ]] && return 0
    local area
    for area in "${only[@]}"; do [[ $area == "$1" ]] && return 0; done
    return 1
}

selected_rows() {
    local area chain arch action detail row_arch
    while IFS=$'\t' read -r area chain row_arch action detail; do
        [[ -n $area ]] || continue
        for arch in "${architectures[@]}"; do
            [[ $row_arch == "$arch" ]] || continue
            selected_area "$area" && printf '%s\t%s\t%s\t%s\t%s\n' "$area" "$chain" "$row_arch" "$action" "$detail"
        done
    done < <(plan)
    return 0
}

if ((print_plan == 1)); then
    selected_rows
    exit 0
fi

# Whether a shell `case` target list in <file> names <target>, whether the
# target is one alternative of several or the whole pattern.
case_target_listed() {  # <file> <target>
    grep -Eq "^[[:space:]]*([[:alnum:]_-]+[[:space:]]*\\|[[:space:]]*)*$2([[:space:]]*\\|[[:space:]]*[[:alnum:]_-]+)*[[:space:]]*\\)" "$1"
}

# Whether the recovery kernel has an x64 entry: 0 when it does, 1 while it
# does not, 2 when the source evidence needed for the answer is absent.
recovery_kernel_has_x64_entry() {  # <build.sh> <x64 Entry.S>
    local build=$1 entry=$2
    [[ -f $build ]] || return 2
    if case_target_listed "$build" x64 || [[ -f $entry ]]; then
        return 0
    fi
    return 1
}

# Whether the recovery boot-set probe has a UEFI chain: 0 when it does, 1
# while it does not, 2 when the source evidence needed for the answer is
# absent.
recovery_probe_has_uefi_chain() {  # <run.sh> <probe directory>
    local runner=$1 directory=$2 candidate
    [[ -f $runner ]] || return 2
    if grep -Eq '(^|[[:space:](|])uefi\)' "$runner"; then
        return 0
    fi
    for candidate in "$directory"/*[Uu][Ee][Ff][Ii]*; do
        [[ -e $candidate ]] && return 0
    done
    return 1
}

# Whether the implementation boundary a matrix row records is still the
# tree's boundary: 0 while it is, 1 when the tree shows every missing piece
# the row depends on, 2 when the evidence itself is absent. These probes are
# source-level capability probes only; they build nothing and never substitute
# harness code for tarboot's test kernel or platform stand-in.
boundary_current() {  # <detail>
    local detail=$1 recovery_build recovery_x64 recovery_run recovery_dir
    local kernel_state chain_state
    recovery_build=$here/../../tarwin-panic/recovery/RecoveryBootSet/build.sh
    recovery_x64=$here/../../tarwin-panic/recovery/RecoveryBootSet/x64/Entry.S
    recovery_run=$here/../../tarwin-panic/recovery/RecoveryBootSet/run.sh
    recovery_dir=$here/../../tarwin-panic/recovery/RecoveryBootSet
    case "$detail" in
        recovery-boot-set-probe-has-no-uefi-chain)
            chain_state=0
            recovery_probe_has_uefi_chain "$recovery_run" "$recovery_dir" || chain_state=$?
            case "$chain_state" in
                0) return 1;;
                1) return 0;;
                *) return 2;;
            esac
            ;;
        recovery-boot-set-probe-has-no-complete-x64-chain)
            # The x64 UEFI recovery boot needs both capabilities. Implementing
            # only one does not make the recorded boundary stale: the chain
            # still cannot be built or booted.
            kernel_state=0
            chain_state=0
            recovery_kernel_has_x64_entry "$recovery_build" "$recovery_x64" || kernel_state=$?
            recovery_probe_has_uefi_chain "$recovery_run" "$recovery_dir" || chain_state=$?
            if ((kernel_state == 2 || chain_state == 2)); then
                return 2
            fi
            if ((kernel_state == 0 && chain_state == 0)); then
                return 1
            fi
            ;;
        *) return 2;;
    esac
    return 0
}

# Whether the soft-reboot probe is still the tree's only soft-reboot chain:
# 0 while the composed kernel image links no tarwin-update module, 1 when
# one does (the probe result can no longer be recorded as the production
# chain's boundary), 2 when the composition evidence itself is absent.
soft_reboot_boundary_current() {
    local build=$here/../../../tessera/build/tarwin-kernel/build-kernel.sh
    [[ -f $build ]] || return 2
    if sed '/^[[:space:]]*#/d' "$build" | grep -q 'tarwin-update/'; then
        return 1
    fi
    return 0
}

rows=$(selected_rows)
[[ -n $rows ]] || { echo "validate-section6.sh: the selection names no matrix entries" >&2; exit 2; }
mkdir -p "$output"
output=$(CDPATH= cd -- "$output" && pwd)
. "$here/toolchain.sh"

# Every suite must see one state of the tree. Snapshot once here; the scripts
# below inherit TARWIN_E2E_ORIGIN and therefore run their already copied selves
# instead of snapshotting again while a background sync changes the workspace.
if [[ ${TARWIN_E2E_LIVE_TREE:-0} != 1 && -z ${TARWIN_E2E_ORIGIN:-} ]]; then
    tools=${TARWIN_E2E_TOOLS:-$output/tools}
    mkdir -p "$tools"
    copy=$(bash "$here/snapshot-tree.sh" "$tools/tree") || exit 2
    TARWIN_E2E_ORIGIN=$here exec bash "$copy/validate-section6.sh" "$output" "${arguments[@]}"
fi

tools=${TARWIN_E2E_TOOLS:-$output/tools}
mkdir -p "$tools" "$output/steps"
report=$output/section6-validation.tsv
printf '# area\tchain\tarchitecture\tresult\tdetail\n' >"$report"

run_row() {  # <area> <chain> <architecture> <detail>
    local area=$1 chain=$2 arch=$3 detail=$4
    local safe="$area-$chain-$arch" step log script code result note
    step=$output/steps/$safe
    log=$step/log
    mkdir -p "$step"
    case "$area/$chain" in
        composition/kernel)
            script=check-composition-boundaries.sh
            echo "== composition kernel $arch"
            code=0
            run env "TARWIN_E2E_TOOLS=$tools" \
                bash "$here/$script" "$step/work" "$arch" >"$log" 2>&1 || code=$?
            ;;
        composition/signed-w0)
            script=check-w0-boundaries.sh
            echo "== composition signed-w0 $arch"
            code=0
            run env "TARWIN_E2E_TOOLS=$tools" \
                bash "$here/$script" "$step/work" "$arch" >"$log" 2>&1 || code=$?
            ;;
        boot-chain/qemu)
            script=run.sh
            echo "== boot-chain qemu $arch"
            code=0
            run env "TARWIN_E2E_TOOLS=$tools" "TARWIN_E2E_WORK=$step/work" \
                bash "$here/$script" --keep "$arch" >"$log" 2>&1 || code=$?
            ;;
        boot-config/*)
            script=boot-config-scenarios.sh
            echo "== boot-config $chain $arch"
            code=0
            run env "TARWIN_E2E_TOOLS=$tools" \
                bash "$here/$script" "$chain" "$arch" "$step/work" >"$log" 2>&1 || code=$?
            ;;
        handoff/*)
            script=handoff-scenarios.sh
            echo "== handoff $chain $arch"
            code=0
            run env "TARWIN_E2E_TOOLS=$tools" \
                bash "$here/$script" "$chain" "$arch" "$step/work" >"$log" 2>&1 || code=$?
            ;;
        slots/*)
            script=slot-scenarios.sh
            echo "== slots $chain $arch"
            code=0
            run env "TARWIN_E2E_TOOLS=$tools" \
                bash "$here/$script" "$chain" "$arch" "$step/work" >"$log" 2>&1 || code=$?
            ;;
        soft-reboot/probe)
            script=soft-reboot.sh
            echo "== soft-reboot probe $arch"
            code=0
            run env "TARWIN_E2E_TOOLS=$tools" \
                bash "$here/$script" "$step/work" "$arch" >"$log" 2>&1 || code=$?
            ;;
        recovery/soc)
            script=recovery-scenarios.sh
            echo "== recovery boot-set $arch"
            code=0
            run env "TARWIN_E2E_TOOLS=$tools" \
                bash "$here/$script" "$step/work" "$arch" >"$log" 2>&1 || code=$?
            ;;
        cpu-bringup/probe)
            script=cpu-scenarios.sh
            echo "== CPU bring-up probe $arch"
            code=0
            run env "TARWIN_E2E_TOOLS=$tools" \
                bash "$here/$script" "$step/work" "$arch" >"$log" 2>&1 || code=$?
            ;;
        *)
            echo "validate-section6.sh: matrix row $area/$chain has no runner" >&2
            exit 2
            ;;
    esac
    case "$code" in
        0) result=passed;;
        2) result=no-verdict;;
        *) result=failed;;
    esac
    note=$detail
    [[ $result == passed ]] || note="$detail,log=steps/$safe/log"
    printf '%s\t%s\t%s\t%s\t%s\n' "$area" "$chain" "$arch" "$result" "$note" >>"$report"
    return "$code"
}

failures=0
without_verdict=0
while IFS=$'\t' read -r area chain arch action detail; do
    [[ -n $area ]] || continue
    if [[ $action == boundary ]]; then
        boundary_state=0
        boundary_current "$detail" || boundary_state=$?
        case "$boundary_state" in
            0)
                printf '%s\t%s\t%s\timplementation-boundary\t%s\n' "$area" "$chain" "$arch" "$detail" >>"$report"
                ;;
            1)
                printf '%s\t%s\t%s\tfailed\t%s\n' "$area" "$chain" "$arch" "$detail,boundary-no-longer-exact" >>"$report"
                failures=$((failures + 1))
                ;;
            *)
                printf '%s\t%s\t%s\tno-verdict\t%s\n' "$area" "$chain" "$arch" "$detail,boundary-evidence-unavailable" >>"$report"
                without_verdict=$((without_verdict + 1))
                ;;
        esac
        continue
    fi
    [[ $action == run ]] || { echo "validate-section6.sh: unknown matrix action $action" >&2; exit 2; }
    if [[ $area/$chain == soft-reboot/probe ]]; then
        # A passing probe is section 6.4 evidence only while it remains the
        # chain the tree has. Once the composed kernel links tarwin-update,
        # the probe is a control and the production-chain validation has to
        # be implemented in this matrix in the same change.
        soft_state=0
        soft_reboot_boundary_current || soft_state=$?
        case "$soft_state" in
            0);;
            1)
                printf '%s\t%s\t%s\tfailed\t%s\n' "$area" "$chain" "$arch" "$detail,boundary-no-longer-exact" >>"$report"
                failures=$((failures + 1))
                continue
                ;;
            *)
                printf '%s\t%s\t%s\tno-verdict\t%s\n' "$area" "$chain" "$arch" "$detail,boundary-evidence-unavailable" >>"$report"
                without_verdict=$((without_verdict + 1))
                continue
                ;;
        esac
    fi
    code=0
    run_row "$area" "$chain" "$arch" "$detail" || code=$?
    case "$code" in
        0);;
        2) without_verdict=$((without_verdict + 1));;
        *) failures=$((failures + 1));;
    esac
done <<< "$rows"

echo "section 6 validation report: $report"
if ((failures > 0)); then
    echo "validate-section6.sh: $failures validation runs failed" >&2
    exit 1
fi
if ((without_verdict > 0)); then
    echo "validate-section6.sh: $without_verdict validation runs produced no verdict" >&2
    exit 2
fi
echo "validate-section6.sh: every runnable validation passed; implementation boundaries are recorded in the report"

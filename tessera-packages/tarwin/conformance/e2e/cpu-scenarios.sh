#!/bin/bash
# Run the architecture owners' bare-metal CPU bring-up probes for Tarwin
# section 6.7 on QEMU. These are the machine proofs of the start mechanism
# and of the security state a secondary processor or hart has before kernel
# code uses it; they are not a model of the kernel's scheduler.
#
#   cpu-scenarios.sh <output directory> [aarch64|x64|rv64]...
#
# aarch64 runs SecondaryEntryProbe: CPU 1 is started through the production
# PSCI conduit and secondary entry, and its handoff, MPIDR, stack, PAC keys,
# SCTLR controls and CPU_OFF transition are checked. x64 runs IPIProbe: CPU 1
# is started with the package's INIT/SIPI commands and takes part in the
# kernel IPI protocol. That probe deliberately uses a harness trampoline on
# processors without supervisor shadow stacks, so it is control-plane evidence
# rather than a claim that the production x64 trampoline was exercised. rv64
# runs IPIProbe: hart 1 is started through SBI HSM into the production
# secondary entry, uses the per-hart control block and shadow-stack state, and
# is stopped again. Exit status is 0 only when every selected probe passed,
# 1 when one failed and 2 when the tools or tree prevented a verdict.
set -euo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
usage="usage: cpu-scenarios.sh <output directory> [aarch64|x64|rv64]..."
if (($# == 0)); then
    echo "$usage" >&2
    exit 2
fi
output=$1
shift
architectures=("$@")
if ((${#architectures[@]} == 0)); then
    architectures=(aarch64 x64 rv64)
fi
for arch in "${architectures[@]}"; do
    case "$arch" in
        aarch64|x64|rv64);;
        *) echo "$usage" >&2; exit 2;;
    esac
done
mkdir -p "$output"
output=$(CDPATH= cd -- "$output" && pwd)
. "$here/toolchain.sh"

if ((${#architectures[@]} > 1)) && [[ -n ${QEMU:-} ]]; then
    echo "cpu-scenarios.sh: QEMU names one machine binary; unset it when validating several architectures" >&2
    exit 2
fi

# The probes compile the architecture package and kcore exactly as kernel
# code is compiled. Snapshot just those packages and their path dependencies
# when this script is run outside the section 6 matrix's whole-tree snapshot.
snapshot_paths=()
for arch in "${architectures[@]}"; do
    case "$arch" in
        aarch64) snapshot_paths+=(tessera-packages/tarwin/tarwin-arch-aarch64);;
        x64) snapshot_paths+=(tessera-packages/tarwin/tarwin-arch-x64);;
        rv64) snapshot_paths+=(tessera-packages/tarwin/tarwin-arch-rv64);;
    esac
done
snapshot_scenario_exec cpu-scenarios.sh "$output" "$output" "${architectures[@]}"

command -v timeout >/dev/null \
    || { echo "cpu-scenarios.sh: no timeout command on PATH" >&2; exit 2; }
command -v clang >/dev/null || [[ -x $bin/clang ]] \
    || { echo "cpu-scenarios.sh: no clang on PATH or beside the Swift toolchain" >&2; exit 2; }
command -v ld.lld >/dev/null || [[ -x $bin/ld.lld ]] \
    || { echo "cpu-scenarios.sh: no ld.lld on PATH or beside the Swift toolchain" >&2; exit 2; }

failures=0
for arch in "${architectures[@]}"; do
    case "$arch" in
        aarch64)
            system=aarch64
            probe=$here/../../tarwin-arch-aarch64/tests/SecondaryEntryProbe/run.sh
            ;;
        x64)
            system=x86_64
            probe=$here/../../tarwin-arch-x64/tests/IPIProbe/run.sh
            ;;
        rv64)
            system=riscv64
            probe=$here/../../tarwin-arch-rv64/tests/IPIProbe/run.sh
            ;;
    esac
    qemu=${QEMU:-qemu-system-$system}
    command -v "$qemu" >/dev/null \
        || { echo "cpu-scenarios.sh: no $qemu on PATH" >&2; exit 2; }
    case "$arch" in
        aarch64|rv64) require_tarboot_soc_qemu "$qemu" "$arch";;
        x64) require_qemu "$qemu";;
    esac
    [[ -f $probe ]] || { echo "cpu-scenarios.sh: the tree has no CPU bring-up probe at $probe" >&2; exit 2; }

    step=$output/$arch
    log=$step/cpu-bringup.log
    mkdir -p "$step"
    echo "== CPU bring-up $arch"
    code=0
    runharness env "PATH=$bin:$PATH" "EMBEDDED_SWIFTC=$swiftc" "TARWIN_E2E_CPU_WORK=$step" \
        sh "$probe" >"$log" 2>&1 || code=$?
    cat "$log"
    if ((code != 0)); then
        echo "cpu-scenarios.sh: $arch CPU bring-up probe failed or produced no verdict (status $code)" >&2
        failures=$((failures + 1))
    fi
done

if ((failures > 0)); then
    exit 1
fi
echo "cpu-scenarios.sh: CPU bring-up validation held for: ${architectures[*]}"

#!/bin/bash
# Run the recovery boot-set end-to-end probe (Tarwin section 6.5 rule 4):
# tarboot selects and enters the signed recovery set on QEMU, and the recovery
# kernel is driven over the machine's serial line through repair, restore,
# erase, reinstallation of both slots and restart.
#
#   recovery-scenarios.sh <output directory> [aarch64|x64|rv64]...
#
# The owner probe exists for the raw-payload chain on aarch64 and rv64. x64
# is accepted explicitly so its exact boundary is reported rather than
# mistaken for an unsupported invocation. Exit status is the owner probe's:
# 0 only when every selected architecture passed, 1 when one did not, 2 when
# the tools or firmware the machine needs are absent, 3 for a chain the tree
# does not implement.
set -euo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
usage="usage: recovery-scenarios.sh <output directory> [aarch64|x64|rv64]..."
if (($# == 0)); then
    echo "$usage" >&2
    exit 2
fi
output=$1
shift
architectures=("$@")
if ((${#architectures[@]} == 0)); then
    architectures=(aarch64 rv64)
fi
for arch in "${architectures[@]}"; do
    case "$arch" in
        aarch64|rv64);;
        x64)
            echo "recovery-scenarios.sh: the recovery boot-set kernel has no x64 entry, so the x64 recovery chain cannot be built" >&2
            exit 3;;
        *) echo "$usage" >&2; exit 2;;
    esac
done
mkdir -p "$output"
output=$(CDPATH= cd -- "$output" && pwd)
. "$here/toolchain.sh"

if ((${#architectures[@]} > 1)) && [[ -n ${QEMU:-} ]]; then
    echo "recovery-scenarios.sh: QEMU names one machine binary; unset it when validating several architectures" >&2
    exit 2
fi
for arch in "${architectures[@]}"; do
    case "$arch" in
        aarch64) system=aarch64;;
        rv64) system=riscv64;;
    esac
    qemu=${QEMU:-qemu-system-$system}
    command -v "$qemu" >/dev/null \
        || { echo "recovery-scenarios.sh: no $qemu on PATH" >&2; exit 2; }
    require_tarboot_soc_qemu "$qemu" "$arch"
done
command -v swtpm >/dev/null \
    || { echo "recovery-scenarios.sh: no swtpm on PATH" >&2; exit 2; }
command -v python3 >/dev/null \
    || { echo "recovery-scenarios.sh: no python3 on PATH" >&2; exit 2; }
command -v timeout >/dev/null \
    || { echo "recovery-scenarios.sh: no timeout command on PATH" >&2; exit 2; }
command -v "${OPENSSL:-openssl}" >/dev/null \
    || { echo "recovery-scenarios.sh: no ${OPENSSL:-openssl} on PATH" >&2; exit 2; }

# The probe builds the recovery package, tarboot, the kernel-image tools and
# their package dependencies. Run it from the same one-state snapshot as the
# other long end-to-end scenarios.
snapshot_paths=(
    tessera-packages/tarwin/tarwin-panic/recovery
    tessera-packages/tarwin/tarboot
    tessera-packages/tarwin/tarwin-image
)
snapshot_scenario_exec recovery-scenarios.sh "$output" "$output" "${architectures[@]}"

probe=$here/../../tarwin-panic/recovery/RecoveryBootSet/run.sh
[[ -f $probe ]] || { echo "recovery-scenarios.sh: the tree has no RecoveryBootSet runner at $probe" >&2; exit 2; }

for arch in "${architectures[@]}"; do
    step=$output/$arch
    mkdir -p "$step"
    echo "== recovery boot-set $arch"
    runharness env "PATH=$bin:$PATH" "EMBEDDED_SWIFTC=$swiftc" \
        "RECOVERY_SET_WORK=$step/work" "RECOVERY_PROBE_SCRATCH=$output/host-tools" \
        sh "$probe" "$arch"
done
echo "recovery-scenarios.sh: recovery boot-set validation held for: ${architectures[*]}"

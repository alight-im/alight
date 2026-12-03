#!/bin/bash
# Run the soft-reboot probe end to end on QEMU for the architectures given
# (default: all three). This is the section 6.4 rule 3 evidence the tree can
# produce today: a real old kernel verifies and measures the next boot set,
# extends the model TPM's PCR 12, parks and releases the second processor,
# enters the new kernel through the reserved trampoline, and the new kernel
# validates its handoff. It is not yet the production chain: the probe is
# not linked into the composed kernel image and no real services take part.
#
#   soft-reboot.sh <work directory> [aarch64|x64|rv64]...
#
# The work directory holds the snapshot and reusable host-tool builds. The
# owner probe streams its console evidence and removes its temporary boot
# artifacts itself. Exit status is the owner probe's: 0 only when every
# selected architecture reached `SOFT-REBOOT-PROBE PASS`, 1 when one did
# not, 2 when the tools the machine needs are absent.
set -euo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
usage="usage: soft-reboot.sh <work directory> [aarch64|x64|rv64]..."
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

command -v timeout >/dev/null \
    || { echo "soft-reboot.sh: no timeout command on PATH" >&2; exit 2; }
for arch in "${architectures[@]}"; do
    case "$arch" in
        aarch64) system=aarch64;;
        x64) system=x86_64;;
        rv64) system=riscv64;;
    esac
    qemu=qemu-system-$system
    command -v "$qemu" >/dev/null \
        || { echo "soft-reboot.sh: no $qemu on PATH" >&2; exit 2; }
    require_qemu "$qemu"
done

# The probe builds several kernels before it boots them. Run it on the same
# one-state snapshot as the other long end-to-end scenarios. Its package
# dependency closure is small; the two files outside that closure are the
# system-call table and change log its generator executables read.
snapshot_paths=(
    tessera-packages/tarwin/tarwin-update
    tessera-packages/tarwin/tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift
    tessera-packages/tarwin/TARWIN-CHANGES.md
)
snapshot_scenario_exec soft-reboot.sh "$output" "$output" "${architectures[@]}"

probe=$here/../../tarwin-update/tests/SoftRebootProbe/run.sh
[[ -f $probe ]] || { echo "soft-reboot.sh: the tree has no SoftRebootProbe runner at $probe" >&2; exit 2; }
echo "soft-reboot.sh: validating the probe composition; the production kernel image and services remain the boundary"
code=0
runharness env "PATH=$bin:$PATH" sh "$probe" "${architectures[@]}" || code=$?
if ((code != 0)); then
    echo "soft-reboot.sh: the probe composition failed; this is still not evidence of the production soft-reboot chain" >&2
    exit "$code"
fi
echo "soft-reboot.sh: soft reboot held on the probe composition for: ${architectures[*]}"

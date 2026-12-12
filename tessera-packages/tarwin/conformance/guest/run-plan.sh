#!/bin/sh
# usage: run-plan.sh <label> <case-key>...
#
# Build the conformance guest for every accepted kernel architecture, boot it
# under QEMU with a plan of the named on-target cases, and require that each
# machine executes the whole plan, reports no failing case and powers off.
# This drives the guest half of the `tarwin-qemu-suite` contract the way
# tarwin-qemu-suite-adapter does (firmware-configuration inputs in, a framed
# transcript on the first serial port out), then scores every serial log with
# the adapter's transcript parser and the controller's checker for each key.
# Machines here are the plain QEMU boards: these cases need processors and
# memory, not the virtualization extensions the adapter enables for other
# suites.
#
# TARWIN_QEMU_RV64_CPU names the rv64 processor model, for a plan whose cases
# use an optional extension; unset, the machine's default processor runs.
# TARWIN_GUEST_ARCHS names the machines to run, for a plan whose cases exist
# on some architectures only; without it every accepted architecture runs.
# TARWIN_QEMU_HARDWARE is extra QEMU options for a plan whose cases need
# hardware the plain boards lack (an IOMMU, PCI devices), given to every
# machine of the run. TARWIN_QEMU_X64_ACCEL names the x64 accelerator, for a
# plan that needs one in particular (instruction counting needs `tcg`);
# without it x64 uses KVM where the host offers it. TARWIN_GUEST_SCORING names
# the test that scores the captures, for a plan whose cases are not all
# expected to pass yet (the System calls suite, scored against its recorded
# boundary); the machines must still execute the whole plan.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../swiftq.sh"
[ $# -ge 2 ] || { echo "usage: run-plan.sh <label> <case-key>..." >&2; exit 2; }
label=$1
shift

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM

archs=${TARWIN_GUEST_ARCHS:-aarch64 x64 rv64}
command -v nice > /dev/null || { echo "$label: nice is not on PATH" >&2; exit 2; }
command -v timeout > /dev/null || { echo "$label: timeout is not on PATH" >&2; exit 2; }
# Preflight the emulator before spending the machine's time on a guest build:
# an unavailable or unknown machine is missing harness evidence, never a
# failed kernel assertion.
for arch in $archs; do
    case $arch in
        aarch64) qemu=qemu-system-aarch64 ;;
        x64) qemu=qemu-system-x86_64 ;;
        rv64) qemu=qemu-system-riscv64 ;;
        *) echo "$label: unknown architecture $arch" >&2; exit 2 ;;
    esac
    command -v "$qemu" > /dev/null || { echo "$label: $qemu is not on PATH" >&2; exit 2; }
done
# shellcheck disable=SC2086
nice -n 10 sh "$here/build.sh" check "$work" $archs

: > "$work/plan.tsv"
planned=0
for key in "$@"; do
    printf '%s\ttarwin\t1\n' "$key" >> "$work/plan.tsv"
    planned=$((planned + 1))
done
collection=5C1F0D1E-8A43-4A57-9D55-0F2F6B1C7A10
printf 'tarwin-conformance-definitions\tv6\t26.11.1\t%s\n' "$collection" > "$work/definitions.tsv"

x64accel=${TARWIN_QEMU_X64_ACCEL:-}
if [ -z "$x64accel" ]; then
    x64accel=tcg
    if [ -w /dev/kvm ]; then x64accel=kvm; fi
fi

for arch in $archs; do
    case $arch in
        aarch64) qemu=qemu-system-aarch64; machine="-accel tcg -machine virt,virtualization=on,gic-version=3 -cpu max" ;;
        x64) qemu=qemu-system-x86_64; machine="-accel $x64accel -machine q35 -cpu max" ;;
        rv64) qemu=qemu-system-riscv64; machine="-accel tcg -machine virt${TARWIN_QEMU_RV64_CPU:+ -cpu $TARWIN_QEMU_RV64_CPU}" ;;
    esac
    serial="$work/$arch.serial.log"
    # A script that attaches a debugger to the machine needs the image's
    # symbols while the machine runs.
    if [ -n "${TARWIN_GUEST_KEEP:-}" ]; then
        mkdir -p "$TARWIN_GUEST_KEEP"
        cp "$work/check.$arch.elf" "$TARWIN_GUEST_KEEP/.check.$arch.elf.tmp"
        mv "$TARWIN_GUEST_KEEP/.check.$arch.elf.tmp" "$TARWIN_GUEST_KEEP/check.$arch.elf"
    fi
    # shellcheck disable=SC2086
    nice -n 10 timeout "${TARWIN_QEMU_TIMEOUT_SECONDS:-900}" "$qemu" $machine \
        -smp "${TARWIN_QEMU_SMP:-4}" -m "${TARWIN_QEMU_MEMORY_MIB:-512}" \
        -display none -nodefaults -monitor none -no-reboot \
        ${TARWIN_QEMU_HARDWARE:-} \
        -kernel "$work/check.$arch.elf" \
        -fw_cfg "name=opt/tarwin/collection,string=$collection" \
        -fw_cfg "name=opt/tarwin/plan,file=$work/plan.tsv" \
        -fw_cfg "name=opt/tarwin/definitions,file=$work/definitions.tsv" \
        -serial "file:$serial" || {
        echo "$label: $arch machine did not power off cleanly" >&2
        tail -n 40 "$serial" >&2 || true
        exit 1
    }
    if [ -n "${TARWIN_GUEST_KEEP:-}" ]; then
        mkdir -p "$TARWIN_GUEST_KEEP"
        cp "$serial" "$TARWIN_GUEST_KEEP/$arch.serial.log"
    fi
    passed=$(grep -a -c "^case-begin	[a-z0-9.-]*	pass	" "$serial" || true)
    if [ -n "${TARWIN_GUEST_SCORING:-}" ]; then
        # The plan's own scoring test decides what each capture must show;
        # here the machine only has to have run the whole plan.
        grep -a -q "^end	tarwin-qemu-suite	complete$" "$serial" || {
            echo "$label: $arch did not complete the plan" >&2
            grep -a "^case-begin\|^end	tarwin-qemu-suite" "$serial" >&2 || true
            exit 1
        }
        echo "$label: $arch executed the plan"
        continue
    fi
    if [ "$passed" -ne "$planned" ] || ! grep -a -q "^end	tarwin-qemu-suite	complete$" "$serial" \
        || grep -a -q "^FAILED " "$serial"; then
        echo "$label: $arch executed $passed of $planned cases successfully" >&2
        grep -a "^case-begin\|^FAILED \|^end	tarwin-qemu-suite" "$serial" >&2 || true
        exit 1
    fi
    echo "$label: $arch executed $passed of $planned cases"
done

# The same bytes through the adapter's parser and the controller's checkers.
printf 'check\n' > "$work/build.txt"
printf '%s\n' "${TARWIN_QEMU_SMP:-4}" > "$work/smp.txt"
printf '%s\n' "$archs" > "$work/archs.txt"
(
    export TARWIN_GUEST_EVIDENCE="$work"
    tarwin_conformance_compile swift test --package-path "$here/.." -j 2 \
        --filter "${TARWIN_GUEST_SCORING:-guestCapturesPassTheAdapterParserAndTheControllerCheckers}"
)
if [ -n "${TARWIN_GUEST_SCORING:-}" ]; then
    echo "$label: the captures passed $TARWIN_GUEST_SCORING"
else
    echo "$label: every capture passed the adapter parser and the controller's checker"
fi

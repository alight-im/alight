#!/bin/sh
# Build the conformance guest for every accepted kernel architecture, boot it
# under QEMU with a plan of its on-target §32 limit cases, and require that
# each machine executes the whole plan, reports no failing case and powers
# off. This drives the guest half of the `tarwin-qemu-suite` contract the way
# tarwin-qemu-suite-adapter does (firmware-configuration inputs in, a framed
# transcript on the first serial port out), then scores every serial log with
# the adapter's transcript parser and the controller's §32 checker. Machines
# here are the plain QEMU boards: the limit cases need processors and memory,
# not the virtualization extensions the adapter enables for other suites.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM

nice -n 10 sh "$here/guest/build.sh" check "$work" aarch64 x64 rv64

keys="cpus physical-memory processes threads-policy handles-default handles-policy
channel-bytes channel-handles queue-default queue-option port-packets
ring-range-and-power-of-two memory-object-bytes timers virtual-machines vcpus
probe-instructions probe-map-entries"
: > "$work/plan.tsv"
planned=0
for key in $keys; do
    printf 'limits.%s\ttarwin\t1\n' "$key" >> "$work/plan.tsv"
    planned=$((planned + 1))
done
collection=5C1F0D1E-8A43-4A57-9D55-0F2F6B1C7A10
printf 'tarwin-conformance-definitions\tv5\t26.11.1\t%s\n' "$collection" > "$work/definitions.tsv"

x64accel=tcg
if [ -w /dev/kvm ]; then x64accel=kvm; fi

for arch in aarch64 x64 rv64; do
    case $arch in
        aarch64) qemu=qemu-system-aarch64; machine="-accel tcg -machine virt,virtualization=on,gic-version=3 -cpu max" ;;
        x64) qemu=qemu-system-x86_64; machine="-accel $x64accel -machine q35 -cpu max" ;;
        rv64) qemu=qemu-system-riscv64; machine="-accel tcg -machine virt" ;;
    esac
    command -v "$qemu" > /dev/null || { echo "limits guest: $qemu is not on PATH" >&2; exit 1; }
    serial="$work/$arch.serial.log"
    # shellcheck disable=SC2086
    nice -n 10 timeout "${TARWIN_QEMU_TIMEOUT_SECONDS:-900}" "$qemu" $machine \
        -smp "${TARWIN_QEMU_SMP:-4}" -m "${TARWIN_QEMU_MEMORY_MIB:-512}" \
        -display none -nodefaults -monitor none -no-reboot \
        -kernel "$work/check.$arch.elf" \
        -fw_cfg "name=opt/tarwin/collection,string=$collection" \
        -fw_cfg "name=opt/tarwin/plan,file=$work/plan.tsv" \
        -fw_cfg "name=opt/tarwin/definitions,file=$work/definitions.tsv" \
        -serial "file:$serial" || {
        echo "limits guest: $arch machine did not power off cleanly" >&2
        tail -n 40 "$serial" >&2 || true
        exit 1
    }
    passed=$(grep -c "^case-begin	limits\.[a-z-]*	pass	" "$serial" || true)
    if [ "$passed" -ne "$planned" ] || ! grep -q "^end	tarwin-qemu-suite	complete$" "$serial" \
        || grep -q "^FAILED " "$serial"; then
        echo "limits guest: $arch executed $passed of $planned cases successfully" >&2
        grep -a "^case-begin\|^FAILED \|^end	tarwin-qemu-suite" "$serial" >&2 || true
        exit 1
    fi
    echo "limits guest: $arch executed $passed of $planned limit cases with concurrent actors"
done

# The same bytes through the adapter's parser and the controller's checker.
printf 'check\n' > "$work/build.txt"
TARWIN_GUEST_EVIDENCE="$work" nice -n 10 swift test --package-path "$here" -j 2 \
    --filter guestLimitCapturesPassTheAdapterParserAndTheLimitChecker
echo "limits guest: every capture passed the adapter parser and the limit checker"

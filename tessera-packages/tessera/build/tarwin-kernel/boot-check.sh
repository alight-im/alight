#!/bin/sh
# Boot a composed kernel image under QEMU and report the stage it reached.
#
#   boot-check.sh <aarch64|x64|rv64> <directory holding tarwin-kernel-<arch>.img/.elf> [seed|-] [panic]
#
# The image is staged by tarwin-image-stage exactly as tarboot hands a kernel
# over (Tarwin §6.6, §7.6): relocated for a drawn virtual base, placed at a
# drawn physical position, entered at its physical entry with a TBIB. The
# check passes when the kernel published the `memory` stage in its boot
# record: it admitted the handoff, built its tables, crossed to its virtual
# base, drew the startup ranges, mapped the direct map, dropped the
# transition window, installed its trap vectors, handed physical memory to
# the page allocator and moved the first thread onto its placed stack — and
# took no exception on the way.
#
# With `panic` the image is the fault-probe variant (build-kernel.sh with
# TARWIN_KERNEL_FAULT_PROBE=1), staged with a panic-record extent. Its first
# boot faults in kernel mode after the bootstrap; the kernel panics, writes
# the panic record and resets through firmware (Tarwin §30.1, §28.4). The
# check passes when the boot after the reset reached the `memory` stage and
# published the cause it found in the record: the record was written,
# committed, preserved across the warm reset and read back.
#
# qemu-system-<arch>, llvm-nm and swift are found on PATH; TARWIN_IMAGE_STAGE
# names a built tarwin-image-stage. The emulated processor has to implement
# what the architecture packages require: QEMU 10.1 or later (rv64 shadow
# stacks; aarch64 `max`). On x64 the kernel refuses a processor without the
# speculation controls of Tarwin §5.1, which QEMU's own processors lack:
# BOOT_X64_CPU names the accelerator and processor to use instead
# (for example "-accel kvm -cpu host").
set -eu
[ $# -ge 2 ] || { echo "usage: boot-check.sh <aarch64|x64|rv64> <directory> [seed|-] [panic]" >&2; exit 2; }
arch=$1; out=$2; seed=${3:-}; mode=${4:-boot}
[ "$seed" = - ] && seed=
variant=; reboot=-no-reboot
case $mode in
    boot) ;;
    panic) variant=-probe; reboot= ;;
    *) echo "boot-check: unknown mode $mode" >&2; exit 2 ;;
esac
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tarwin=$(CDPATH= cd -- "$here/../../../tarwin" && pwd)
tool() {
    found=$(command -v "$1" || true)
    [ -n "$found" ] || { echo "boot-check: $1 is required on PATH" >&2; exit 2; }
    printf '%s\n' "$found"
}
nm=$(tool "${NM:-llvm-nm}")
stage=${TARWIN_IMAGE_STAGE:-}
if [ -z "$stage" ]; then
    nice -n 10 swift build -j 2 -c release --package-path "$tarwin/tarwin-image" \
        --product tarwin-image-stage >&2
    stage="$(swift build -c release --package-path "$tarwin/tarwin-image" --show-bin-path)/tarwin-image-stage"
fi

image="$out/tarwin-kernel-$arch$variant.img"; elf="$out/tarwin-kernel-$arch$variant.elf"
ram="$out/tarwin-kernel-$arch$variant.ram"; log="$out/boot-$arch$variant.log"
monitor="$out/boot-$arch$variant.monitor"
case $arch in
    aarch64)
        qemu=$(tool qemu-system-aarch64); load=0x41000000; memory=0x40000000:0x8000000; extra=
        machine="-machine virt,virtualization=on,gic-version=3 -cpu max -device loader,file=$ram,addr=$load,force-raw=on -device loader,addr=$load,cpu-num=0" ;;
    x64)
        qemu=$(tool qemu-system-x86_64); load=0x100000; memory=0x100000:0x7000000; extra=
        machine="-machine q35 ${BOOT_X64_CPU:--cpu max} $reboot -kernel $ram" ;;
    rv64)
        qemu=$(tool qemu-system-riscv64); load=0x80000000; memory=0x80000000:0x8000000; extra=--machine-entry
        machine="-machine virt -cpu max -bios none -kernel $ram" ;;
    *) echo "boot-check: unknown architecture $arch" >&2; exit 2 ;;
esac
if [ "$mode" = panic ]; then
    extra="$extra --panic-record 0x100000"
    # QEMU's virt machine has a SiFive test finisher there; the staging code
    # stands in for the SBI firmware's system reset with it.
    [ "$arch" = rv64 ] && extra="$extra --machine-reset 0x100000"
fi

# shellcheck disable=SC2086
placed=$("$stage" "$arch" "$image" "$ram" --load "$load" --ram "$memory" $extra ${seed:+--seed "$seed"})
printf '%s\n' "$placed"
physical=$(printf '%s\n' "$placed" | sed -n 's/^ *physical \([0-9a-f]*\) .*/\1/p')
record=$("$nm" "$elf" | sed -n 's/^\([0-9a-f]*\) . __tarwin_boot_record$/\1/p')
[ -n "$physical" ] && [ -n "$record" ] || { echo "boot-check: no placement or record symbol" >&2; exit 1; }
word=$(printf '0x%x' $((0x$physical + 0x$record + 4088)))
previous=$(printf '0x%x' $((0x$physical + 0x$record + 4072)))

# shellcheck disable=SC2086
(sleep "${BOOT_SECONDS:-5}"; echo "xp /1gx $word"; echo "xp /1gx $previous"; sleep 1; echo quit) |
    "$qemu" $machine -m 128M -smp 1 -display none -serial null -monitor stdio \
        -d int -D "$log" > "$monitor" 2>&1 || true
value=$(sed -n 's/^[0-9a-f]*: 0x\([0-9a-f]*\).*/\1/p' "$monitor" | tr -d '\r' | sed -n 1p)
code=$(sed -n 's/^[0-9a-f]*: 0x\([0-9a-f]*\).*/\1/p' "$monitor" | tr -d '\r' | sed -n 2p)
# Machine-mode firmware entry on rv64 and the x64 mode switch take no
# exception either; any exception record means the kernel faulted.
faults=$(grep -c -E 'Taking exception|riscv_cpu_do_interrupt|check_exception|^ *[0-9]+: v=' "$log" || true)
echo "stage word $word = ${value:-unreadable}, previous panic ${code:-unreadable}, exceptions $faults"
if [ "$mode" = panic ]; then
    # "TARWIN-P", the first eight bytes of a section 35 panic code.
    [ "$value" = 54415257494e0004 ] && [ "$code" = 502d4e4957524154 ] && [ "$faults" != 0 ] || {
        echo "boot-check: $arch did not panic, reset and find its panic record" >&2; exit 1; }
    echo "boot-check: $arch panicked, reset and found its panic record"
    exit 0
fi
[ "$value" = 54415257494e0004 ] && [ "$code" = 0000000000000000 ] && [ "$faults" = 0 ] || {
    echo "boot-check: $arch did not reach the memory stage" >&2; exit 1; }
echo "boot-check: $arch reached the memory stage"

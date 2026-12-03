#!/bin/sh
# Boot a composed kernel image under QEMU and report the stage it reached.
#
#   boot-check.sh <aarch64|x64|rv64> <directory holding tarwin-kernel-<arch>.img/.elf> [seed]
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
# qemu-system-<arch>, llvm-nm and swift are found on PATH; TARWIN_IMAGE_STAGE
# names a built tarwin-image-stage. The emulated processor has to implement
# what the architecture packages require: QEMU 10.1 or later (rv64 shadow
# stacks; aarch64 `max`). On x64 the kernel refuses a processor without the
# speculation controls of Tarwin §5.1, which QEMU's own processors lack:
# BOOT_X64_CPU names the accelerator and processor to use instead
# (for example "-accel kvm -cpu host").
set -eu
[ $# -ge 2 ] || { echo "usage: boot-check.sh <aarch64|x64|rv64> <directory> [seed]" >&2; exit 2; }
arch=$1; out=$2; seed=${3:-}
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

image="$out/tarwin-kernel-$arch.img"; elf="$out/tarwin-kernel-$arch.elf"
ram="$out/tarwin-kernel-$arch.ram"; log="$out/boot-$arch.log"; monitor="$out/boot-$arch.monitor"
case $arch in
    aarch64)
        qemu=$(tool qemu-system-aarch64); load=0x41000000; memory=0x40000000:0x8000000; extra=
        machine="-machine virt,virtualization=on,gic-version=3 -cpu max -device loader,file=$ram,addr=$load,force-raw=on -device loader,addr=$load,cpu-num=0" ;;
    x64)
        qemu=$(tool qemu-system-x86_64); load=0x100000; memory=0x100000:0x7000000; extra=
        machine="-machine q35 ${BOOT_X64_CPU:--cpu max} -no-reboot -kernel $ram" ;;
    rv64)
        qemu=$(tool qemu-system-riscv64); load=0x80000000; memory=0x80000000:0x8000000; extra=--machine-entry
        machine="-machine virt -cpu max -bios none -kernel $ram" ;;
    *) echo "boot-check: unknown architecture $arch" >&2; exit 2 ;;
esac

# shellcheck disable=SC2086
placed=$("$stage" "$arch" "$image" "$ram" --load "$load" --ram "$memory" $extra ${seed:+--seed "$seed"})
printf '%s\n' "$placed"
physical=$(printf '%s\n' "$placed" | sed -n 's/^ *physical \([0-9a-f]*\) .*/\1/p')
record=$("$nm" "$elf" | sed -n 's/^\([0-9a-f]*\) . __tarwin_boot_record$/\1/p')
[ -n "$physical" ] && [ -n "$record" ] || { echo "boot-check: no placement or record symbol" >&2; exit 1; }
word=$(printf '0x%x' $((0x$physical + 0x$record + 4088)))

# shellcheck disable=SC2086
(sleep "${BOOT_SECONDS:-5}"; echo "xp /1gx $word"; sleep 1; echo quit) |
    "$qemu" $machine -m 128M -smp 1 -display none -serial null -monitor stdio \
        -d int -D "$log" > "$monitor" 2>&1 || true
value=$(sed -n 's/^[0-9a-f]*: 0x\([0-9a-f]*\).*/\1/p' "$monitor" | tr -d '\r' | head -n 1)
# Machine-mode firmware entry on rv64 and the x64 mode switch take no
# exception either; any exception record means the kernel faulted.
faults=$(grep -c -E 'Taking exception|riscv_cpu_do_interrupt|check_exception|^ *[0-9]+: v=' "$log" || true)
echo "stage word $word = ${value:-unreadable}, exceptions $faults"
[ "$value" = 54415257494e0004 ] && [ "$faults" = 0 ] || { echo "boot-check: $arch did not reach the memory stage" >&2; exit 1; }
echo "boot-check: $arch reached the memory stage"

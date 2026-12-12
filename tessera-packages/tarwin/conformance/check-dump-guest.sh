#!/bin/sh
# Boot the conformance guest on aarch64, x64 and rv64 under QEMU with the
# on-target `trace.debug-dump` case (§28.4 rule 3) and three disks: one behind
# QEMU's NVMe controller, one behind a virtio block device and one behind its
# UFS host controller. The guest's polled writers take each controller over
# and write a kernel memory dump to a dump partition on its disk.
#
# The serial captures are scored as every guest plan is (guest/run-plan.sh).
# Then the host reads the disk images QEMU wrote and holds each to the
# guest's capture (tarwin-trace/debug-image `GuestDumpEvidence`): a committed
# dump where the guest says, every dumped byte regenerated and compared, and
# every byte outside the dump still the filler written here.
#
# QEMU has a UFS device from 8.2 on.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/swiftq.sh"
archs=${TARWIN_GUEST_ARCHS:-aarch64 x64 rv64}
for arch in $archs; do
    case $arch in
        aarch64) qemu=qemu-system-aarch64 ;;
        x64) qemu=qemu-system-x86_64 ;;
        rv64) qemu=qemu-system-riscv64 ;;
        *) echo "dump guest: unknown architecture $arch" >&2; exit 2 ;;
    esac
    command -v "$qemu" > /dev/null || { echo "dump guest: $qemu is not on PATH" >&2; exit 2; }
    "$qemu" -device help 2>&1 | grep -q '^name "ufs-lu"' || {
        echo "dump guest: $qemu has no UFS device; QEMU 8.2 or later is required" >&2; exit 2; }
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
# Each disk is 32 MiB of a filler byte no dump is made of.
filler=90
printf '%s\n' "$filler" > "$work/filler.txt"
printf '%s\n' "$archs" > "$work/archs.txt"
for arch in $archs; do
    for device in nvme virtio-blk ufs; do
        head -c 33554432 /dev/zero | tr '\000' '\132' > "$work/$arch.$device.img"
    done
    TARWIN_GUEST_ARCHS=$arch TARWIN_GUEST_KEEP="$work" \
    TARWIN_QEMU_HARDWARE="-drive file=$work/$arch.nvme.img,if=none,format=raw,cache=writethrough,id=dump-nvme \
-device nvme,drive=dump-nvme,serial=tarwin-dump \
-drive file=$work/$arch.virtio-blk.img,if=none,format=raw,cache=writethrough,id=dump-virtio \
-device virtio-blk-pci-non-transitional,drive=dump-virtio \
-device ufs,id=dump-ufs \
-drive file=$work/$arch.ufs.img,if=none,format=raw,cache=writethrough,id=dump-ufs-disk \
-device ufs-lu,drive=dump-ufs-disk,bus=dump-ufs,lun=0" \
        nice -n 10 sh "$here/guest/run-plan.sh" "dump guest" trace.debug-dump
done

(
    export TARWIN_DUMP_EVIDENCE="$work"
    tarwin_conformance_compile swift test \
        --package-path "$here/../tarwin-trace/debug-image" -j 2 \
        --filter guestDumpsOnQemuDevicesHoldTheMemoryTheGuestDumped
)
echo "dump guest: every disk holds the dump its guest wrote, and nothing else changed"

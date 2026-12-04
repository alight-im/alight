#!/bin/sh
# Boot the conformance guest under QEMU with a plan of the on-target driver
# restart case (§19.6, the §34.1 Devices suite: driver restart under load with
# fault injection) and score the capture with the adapter's transcript parser
# and the controller's checkers (guest/run-plan.sh).
#
# `device.restart-under-load` needs a block device the kernel can isolate and
# reset: a virtio-blk function below a PCI Express root port (the function
# has a function-level reset only there), speaking the modern interface
# through the machine's SMMUv3 (`iommu_platform=on`), over a scratch disk
# image this script makes and removes. It runs on the aarch64 machine. The
# other Devices cases expect a machine with exactly their two test devices
# (check-devices-guest.sh), so this one boots its own.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
command -v qemu-system-aarch64 > /dev/null || {
    echo "device restart guest: qemu-system-aarch64 is not on PATH" >&2; exit 1; }
major=$(qemu-system-aarch64 --version | sed -n 's/^QEMU emulator version \([0-9][0-9]*\)\..*/\1/p')
case $major in
    ''|*[!0-9]*) echo "device restart guest: cannot read the QEMU version" >&2; exit 1 ;;
esac
[ "$major" -ge 8 ] || {
    echo "device restart guest: QEMU $major has no SMMUv3 global bypass register; 8.0 or later is required" >&2
    exit 1; }
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
trap 'exit 1' HUP INT TERM
case $scratch in
    *[[:space:],]*) echo "device restart guest: the temporary directory's name cannot be passed to QEMU" >&2; exit 1 ;;
esac
# One mebibyte of zeros: the case reads blocks it has not written as zeros.
dd if=/dev/zero of="$scratch/disk.img" bs=65536 count=16 2> /dev/null
TARWIN_GUEST_ARCHS=aarch64 \
TARWIN_QEMU_HARDWARE="-machine iommu=smmuv3 -device pcie-root-port,id=rp0,chassis=1 -drive if=none,id=d0,format=raw,file=$scratch/disk.img -device virtio-blk-pci,bus=rp0,drive=d0,disable-legacy=on,iommu_platform=on" \
    nice -n 10 sh "$here/guest/run-plan.sh" "device restart guest" device.restart-under-load

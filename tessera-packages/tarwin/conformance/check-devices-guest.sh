#!/bin/sh
# Boot the conformance guest under QEMU with a plan of its on-target Devices
# cases (§19, the §34.1 Devices suite) and score every capture with the
# adapter's transcript parser and the controller's checkers
# (guest/run-plan.sh).
#
# `device.dma-isolation` needs a machine with a translation unit in front of
# its PCI host bridge and bus-mastering devices behind it: the kernel's IOMMU
# backend programs the emulated unit, and two `edu` test devices try to reach
# memory through it. It runs on the aarch64 machine, whose unit is an SMMUv3.
# QEMU's SMMUv3 has the global bypass register the kernel's boot fence needs
# from QEMU 8.0 on.
#
# `device.interrupts` uses the same two devices: their interrupt pins are
# level-sensitive lines of the machine's GICv3, which the kernel's interrupt
# binding masks and unmasks.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
command -v qemu-system-aarch64 > /dev/null || {
    echo "devices guest: qemu-system-aarch64 is not on PATH" >&2; exit 2; }
major=$(qemu-system-aarch64 --version | sed -n 's/^QEMU emulator version \([0-9][0-9]*\)\..*/\1/p')
case $major in
    ''|*[!0-9]*) echo "devices guest: cannot read the QEMU version" >&2; exit 2 ;;
esac
[ "$major" -ge 8 ] || {
    echo "devices guest: QEMU $major has no SMMUv3 global bypass register; 8.0 or later is required" >&2
    exit 2; }
TARWIN_GUEST_ARCHS=aarch64 \
TARWIN_QEMU_HARDWARE="-machine iommu=smmuv3 -device edu -device edu" \
    exec nice -n 10 sh "$here/guest/run-plan.sh" "devices guest" device.dma-isolation device.interrupts

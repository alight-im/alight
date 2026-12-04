#!/bin/sh
# Boot the conformance guest under QEMU with a plan of the on-target hot-plug
# case (§19.1 and §19.6 step 5, the §34.1 Devices suite: hot-plug and surprise
# removal) and score the capture with the adapter's transcript parser and the
# controller's checkers (guest/run-plan.sh).
#
# `device.hotplug-removal` needs an empty PCI Express hot-plug slot behind the
# machine's SMMUv3 and somebody to put a card in it and press its attention
# button. The slot is a root port; the somebody is this script, on QEMU's
# monitor. The image asks by writing the root port's Interrupt Line register,
# which `info pci` shows: the low four bits say what it wants (1: a virtio-blk
# card in the slot, 2: the button pressed, which is what `device_del` does to
# a powered card), the high four number the request. Every card is over
# the same scratch disk image, which this script makes and removes. It runs
# on the aarch64 machine.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
command -v qemu-system-aarch64 > /dev/null || {
    echo "device hot-plug guest: qemu-system-aarch64 is not on PATH" >&2; exit 2; }
major=$(qemu-system-aarch64 --version | sed -n 's/^QEMU emulator version \([0-9][0-9]*\)\..*/\1/p')
case $major in
    ''|*[!0-9]*) echo "device hot-plug guest: cannot read the QEMU version" >&2; exit 2 ;;
esac
[ "$major" -ge 8 ] || {
    echo "device hot-plug guest: QEMU $major has no SMMUv3 global bypass register; 8.0 or later is required" >&2
    exit 2; }
scratch=$(mktemp -d)
operator=
cleanup() {
    [ -z "$operator" ] || kill "$operator" 2> /dev/null || :
    [ ! -s "$scratch/reader" ] || kill "$(cat "$scratch/reader")" 2> /dev/null || :
    rm -rf "$scratch"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
case $scratch in
    *[[:space:],]*) echo "device hot-plug guest: the temporary directory's name cannot be passed to QEMU" >&2; exit 2 ;;
esac
# One mebibyte of zeros: the case reads blocks it has not written as zeros.
dd if=/dev/zero of="$scratch/disk.img" bs=65536 count=16 2> /dev/null
mkfifo "$scratch/monitor.in" "$scratch/monitor.out"

# The machine's operator. Both ends wait here until QEMU opens the monitor,
# and the loop ends when QEMU does (the write fails).
operate() {
    cat "$scratch/monitor.out" > "$scratch/monitor.log" &
    echo $! > "$scratch/reader"
    exec 3> "$scratch/monitor.in"
    last=0
    card=0
    while printf 'info pci\n' >&3 2> /dev/null; do
        sleep 1
        value=$(tr -d '\r' < "$scratch/monitor.log" | awk '
            /PCI bridge:/ { bridge = 1; next }
            bridge && /IRQ [0-9]+,/ { sub(/.*IRQ /, ""); sub(/,.*/, ""); value = $0; bridge = 0 }
            END { print value }')
        [ -n "$value" ] && [ "$value" != "$last" ] || continue
        last=$value
        case $((value % 16)) in
            # Each card gets a drive of its own over the one image: QEMU keeps
            # a removed card's drive for a while after the card left the slot.
            1) card=$((card + 1))
               printf 'drive_add 0 if=none,id=disk%s,format=raw,file=%s,file.locking=off\n' \
                   "$card" "$scratch/disk.img" >&3
               printf 'device_add virtio-blk-pci,bus=rp0,drive=disk%s,disable-legacy=on,iommu_platform=on,id=card%s\n' \
                   "$card" "$card" >&3 ;;
            2) printf 'device_del card%s\n' "$card" >&3 ;;
        esac
    done
}
operate &
operator=$!

TARWIN_GUEST_ARCHS=aarch64 \
TARWIN_QEMU_HARDWARE="-machine iommu=smmuv3 -device pcie-root-port,id=rp0,chassis=1 -chardev pipe,id=operator,path=$scratch/monitor -mon chardev=operator,mode=readline" \
    nice -n 10 sh "$here/guest/run-plan.sh" "device hot-plug guest" device.hotplug-removal

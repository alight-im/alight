#!/bin/sh
# Host check of the machine device tree the stand-in publishes: compiles
# DeviceTree.swift and the machine evidence chain in Main.swift (the same
# sources the freestanding application uses) with the host compiler, builds
# the tree of a synthetic machine and validates its structure and contents
# with check-tree.py. Usage: sh check-tree.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
. "$here/../../../swiftq.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tarboot_swiftq swiftc -O -o "$work/check-tree" "$here/DeviceTree.swift" "$here/Main.swift" "$here/check-tree-main.swift"
"$work/check-tree" "$work/machine.dtb"
python3 "$here/check-tree.py" "$work/machine.dtb" > "$work/machine.nodes"

require() {
  grep -q "$1" "$work/machine.nodes" || {
    echo "check-tree: missing: $1" >&2
    cat "$work/machine.nodes" >&2
    exit 1
  }
}
require 'memory@40000000 {'
require 'reg = <0x0 0x40000000 0x0 0x80000000>'
require 'device_type = "memory"'
require 'cpu@0 {'
require 'cpu@3 {'
require 'cpu-map {'
require 'core3 {'
require 'cpu = <0x8004>'
require 'cpu = <0x8001>'
require 'compatible = "arm,cortex-a57"'
require 'enable-method = "psci"'
require 'i-cache-size = <0x10000>'
require 'd-cache-size = <0x10000>'
require 'intc@8000000 {'
require 'compatible = "arm,gic-v3"'
require 'interrupt-controller'
require '#redistributor-regions = <0x1>'
require 'reg = <0x0 0x8000000 0x0 0x10000 0x0 0x80a0000 0x0 0xf60000>'
require 'its@8080000 {'
require 'compatible = "arm,gic-v3-its"'
require 'msi-controller'
require 'msi-map = <0x0 0x8006 0x0 0x10000>'
require 'smmuv3@9050000 {'
require 'compatible = "arm,smmu-v3"'
require 'reg = <0x0 0x9050000 0x0 0x20000>'
require 'interrupts = <0x0 0x4a 0x1 0x0 0x4b 0x1 0x0 0x4c 0x1 0x0 0x4d 0x1>'
require 'interrupt-names = "eventq priq cmdq-sync gerror"'
require '#iommu-cells = <0x1>'
require 'pcie@10000000 {'
require 'compatible = "pci-host-ecam-generic"'
require 'device_type = "pci"'
require 'linux,pci-domain = <0x0>'
require 'bus-range = <0x0 0xff>'
require 'reg = <0x40 0x10000000 0x0 0x10000000>'
require 'ranges = <0x1000000 0x0 0x0 0x0 0x3eff0000 0x0 0x10000 0x2000000 0x0 0x10000000 0x0 0x10000000 0x0 0x2eff0000 0x3000000 0x80 0x0 0x80 0x0 0x80 0x0>'
require '#interrupt-cells = <0x1>'
require 'interrupt-map-mask = <0x1800 0x0 0x0 0x7>'
require 'interrupt-map = <0x0 0x0 0x0 0x1 0x8005 0x0 0x0 0x0 0x3 0x4'
require ' 0x800 0x0 0x0 0x1 0x8005 0x0 0x0 0x0 0x4 0x4'
require ' 0x1800 0x0 0x0 0x4 0x8005 0x0 0x0 0x0 0x5 0x4'
require 'iommu-map = <0x0 0x8007 0x0 0x10000>'
require 'always-on'
require 'compatible = "arm,armv8-timer arm,armv7-timer"'
require 'interrupts = <0x1 0xd 0x4 0x1 0xe 0x4 0x1 0xb 0x4 0x1 0xa 0x4 0x1 0xc 0x4>'
require 'interrupts = <0x1 0x9 0x4>'
require 'pmu {'
require 'compatible = "arm,armv8-pmuv3"'
require 'interrupts = <0x1 0x7 0x4>'
require 'arm,psci-1.0'
require 'method = "smc"'
require 'cpu_suspend = <0xc4000001>'
require 'cpu_off = <0x84000002>'
require 'cpu_on = <0xc4000003>'
require 'migrate = <0xc4000005>'
require 'pl011@9000000 {'
require 'compatible = "arm,pl011 arm,primecell"'
require 'clock-names = "uartclk apb_pclk"'
require 'pl031@9010000 {'
require 'compatible = "arm,pl031 arm,primecell"'
require 'reg = <0x0 0x9010000 0x0 0x1000>'
require 'interrupts = <0x0 0x2 0x4>'
require 'pl061@9030000 {'
require 'compatible = "arm,pl061 arm,primecell"'
require 'reg = <0x0 0x9030000 0x0 0x1000>'
require 'interrupts = <0x0 0x7 0x4>'
require 'gpio-controller'
require 'gpio-keys {'
require 'poweroff {'
require 'gpios = <0x8008 0x3 0x0>'
require 'fw-cfg@9020000 {'
require 'platform-bus@c000000 {'
require 'compatible = "qemu,platform simple-bus"'
require 'ranges = <0x0 0x0 0xc000000 0x2000000>'
require 'virtio_mmio@a000000 {'
require 'virtio_mmio@a003e00 {'
require 'compatible = "virtio,mmio"'
require 'reg = <0x0 0xa003e00 0x0 0x200>'
require 'interrupts = <0x0 0x2f 0x1>'
require 'flash@0 {'
require 'compatible = "cfi-flash"'
require 'reg = <0x0 0x0 0x0 0x4000000 0x0 0x4000000 0x0 0x4000000>'
require 'apb-pclk {'
require 'compatible = "fixed-clock"'
require 'clock-frequency = <0x16e3600>'
require 'aliases {'
require 'serial0 = "/pl011@9000000"'
require 'chosen {'
require 'stdout-path = "/pl011@9000000"'
count=$(grep -c 'virtio_mmio@' "$work/machine.nodes")
[ "$count" = 32 ] || {
  echo "check-tree: $count virtio-mmio transports, want 32" >&2
  exit 1
}
# The disabled processor must not appear.
if grep -q 'cpu@4' "$work/machine.nodes"; then
  echo "check-tree: a disabled processor is in the tree" >&2
  exit 1
fi

# Exactness against the machine's own statement: when qemu-system-aarch64
# is on PATH, the tree QEMU writes for the machine run.sh starts (virt with
# virtualization, a GICv3 and the SMMUv3, the `max` processor, four
# processors) is the reference, and check-qemu-exact.py requires every node
# and property of the fixed machine design to be byte-identical but the
# three deliberate differences it names. Without QEMU the structural checks
# above still stand and the exactness proof is skipped.
if command -v "${QEMU:-qemu-system-aarch64}" >/dev/null 2>&1; then
  qemu_blob="$work/qemu.dtb"
  # QEMU writes the tree at machine creation and exits nonzero from the
  # run it never starts, so the exit status is not the evidence: the blob
  # it wrote is, and check-qemu-exact.py reads it strictly.
  "${QEMU:-qemu-system-aarch64}" \
    -machine "virt,virtualization=on,gic-version=3,iommu=smmuv3,dumpdtb=$qemu_blob" \
    -cpu max -smp 4 -m 1024 -display none -daemonize || true
  [ -s "$qemu_blob" ] || {
    echo "check-tree: qemu-system-aarch64 wrote no device tree" >&2
    exit 1
  }
  python3 "$here/check-qemu-exact.py" "$work/machine.dtb" "$qemu_blob"
else
  echo "check-tree: no qemu-system-aarch64 on PATH; machine-exactness proof skipped" >&2
fi
echo "check-tree: PASS"

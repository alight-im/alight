#!/bin/sh
# Host check of the machine device tree the stand-in publishes: compiles
# DeviceTree.swift (the same source the freestanding application uses) with
# the host compiler, builds the tree of a synthetic machine and validates
# its structure and contents with check-tree.py. Usage: sh check-tree.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -O -o "$work/check-tree" "$here/DeviceTree.swift" "$here/check-tree-main.swift"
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
require 'reg = <0x0 0x40000000 0x0 0x40000000>'
require 'device_type = "memory"'
require 'cpu@0 {'
require 'cpu@3 {'
require 'enable-method = "psci"'
require 'intc@8000000 {'
require 'compatible = "arm,gic-v3"'
require 'interrupt-controller'
require '#redistributor-regions = <0x1>'
require 'reg = <0x0 0x8000000 0x0 0x10000 0x0 0x80a0000 0x0 0xf60000>'
require 'its@8080000 {'
require 'compatible = "arm,gic-v3-its"'
require 'msi-controller'
require 'msi-map = <0x0 0x2 0x0 0x10000>'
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
require 'interrupt-map = <0x0 0x0 0x0 0x1 0x1 0x0 0x0 0x0 0x3 0x4'
require ' 0x800 0x0 0x0 0x1 0x1 0x0 0x0 0x0 0x4 0x4'
require ' 0x1800 0x0 0x0 0x4 0x1 0x0 0x0 0x0 0x5 0x4'
require 'iommu-map = <0x0 0x3 0x0 0x10000>'
require 'compatible = "arm,armv8-timer"'
require 'always-on'
require 'interrupts = <0x1 0xd 0x4 0x1 0xe 0x4 0x1 0xb 0x4 0x1 0xa 0x4>'
require 'arm,psci-1.0'
require 'method = "hvc"'
require 'pl011@9000000 {'
require 'fw-cfg@9020000 {'
# The disabled processor must not appear.
if grep -q 'cpu@4' "$work/machine.nodes"; then
  echo "check-tree: a disabled processor is in the tree" >&2
  exit 1
fi
echo "check-tree: PASS"

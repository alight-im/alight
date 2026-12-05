#!/bin/sh
# Execute TarwinPower's memory-mapped performance port on bare-metal aarch64
# QEMU: mapping admission, byte/word/double-word/quad-word accesses,
# read-merge-write field preservation, refusal before partial writes,
# maximum-before-desired write order, maximum-only operation and a whole
# register request. QEMU's virt machine has no SCMI fast channel, so the
# probe maps ordinary RAM where a kernel would map the channel registers;
# the boundary under test is the production embedded port itself.
#
# AARCH64_QEMU names the emulator to use; EMBEDDED_SWIFTC names the
# swift.org toolchain compiler when the `swiftc` on PATH cannot build
# freestanding Embedded Swift. Without QEMU the probe reports that it did
# not run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${AARCH64_QEMU:-qemu-system-aarch64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "aarch64 memory performance port: NOT RUN, no $qemu"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s "$qemu" \
  -machine virt,gic-version=3,secure=on,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -bios "$out/reset.bin" \
  -device loader,file="$out/aarch64-performance-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu aarch64 memory performance probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-POWER-PERF' "$out/qemu.log" >/dev/null

echo "aarch64 memory performance port: mapped-access widths, field preservation, refusal atomicity and write order passed"

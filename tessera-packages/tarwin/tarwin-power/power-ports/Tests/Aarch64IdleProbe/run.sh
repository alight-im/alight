#!/bin/sh
# Execute TarwinPowerPorts' aarch64 idle port on QEMU: WFI through a port
# without firmware context, PSCI CPU_SUSPEND standby and power-down states
# through `ArmIdlePort`, admission refusal for entries the port does not
# have, reserved-parameter rejection before firmware, firmware-error
# rejection after it, and full register restoration after firmware really
# discards the CPU. The EL3 firmware stand-in and bare-metal boot harness
# are the architecture package's firmware-idle ones; Probe.swift is the
# power port's.
#
# AARCH64_QEMU names the emulator to use; EMBEDDED_SWIFTC names the
# swift.org toolchain compiler when the `swiftc` on PATH cannot build
# freestanding Embedded Swift. Without QEMU the probe reports that it did
# not run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${AARCH64_QEMU:-qemu-system-aarch64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "aarch64 power idle: NOT RUN, no $qemu"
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
  -device loader,file="$out/aarch64-idle-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu aarch64 power idle probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-POWER-IDLE' "$out/qemu.log" >/dev/null

echo "aarch64 power idle: WFI, PSCI CPU_SUSPEND admission, context loss and restoration passed"

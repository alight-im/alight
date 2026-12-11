#!/bin/sh
# Execute TarwinPowerPorts' aarch64 terminal-power port on QEMU twice. The
# first boot ends in PSCI SYSTEM_OFF and the second in the original PSCI
# SYSTEM_RESET. Before either accepted terminal call, each boot proves that
# firmware refusal and malformed terminal returns are pre-effect false
# answers and that the machine boundary saw the exact function number with
# zero operands. The EL3 firmware stand-in reports the accepted operation;
# a return to the probe after acceptance is failure.
#
# AARCH64_QEMU names the emulator to use; EMBEDDED_SWIFTC names the
# swift.org toolchain compiler when the `swiftc` on PATH cannot build
# freestanding Embedded Swift. Without QEMU the probe reports that it did
# not run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${AARCH64_QEMU:-qemu-system-aarch64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "aarch64 system power port: NOT RUN, no $qemu"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

run_probe() { # image, log name, expected marker, label
  set +e
  timeout 120s "$qemu" \
    -machine virt,gic-version=3,secure=on,virtualization=on \
    -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
    -serial none -monitor none -bios "$out/reset.bin" \
    -device loader,file="$1" \
    -semihosting-config enable=on,target=native \
    >"$out/$2" 2>&1
  status=$?
  set -e
  cat "$out/$2"
  if [ "$status" -ne 0 ]; then
    echo "qemu aarch64 system power probe ($4) exited with status $status" >&2
    exit 1
  fi
  grep -Fx "$3" "$out/$2" >/dev/null
}

run_probe "$out/aarch64-system-power-off-probe.elf" \
  poweroff.log AARCH64-POWER-OFF-ACCEPTED power-off
run_probe "$out/aarch64-system-power-restart-probe.elf" \
  restart.log AARCH64-POWER-RESET-ACCEPTED restart

echo "aarch64 system power port: PSCI refusal decoding, exact SYSTEM_OFF/SYSTEM_RESET requests and terminal non-return passed"

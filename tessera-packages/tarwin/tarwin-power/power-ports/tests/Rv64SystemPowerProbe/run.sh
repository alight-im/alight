#!/bin/sh
# Execute TarwinPowerPorts' rv64 terminal-power port on QEMU twice. The
# first boot ends in SBI SRST shutdown and the second in cold reboot. Before
# either accepted terminal call, each boot proves that firmware refusal and
# malformed terminal returns are pre-effect false answers and that machine
# mode saw the exact reset type and zero reason. The machine-mode firmware
# stand-in reports the accepted transition; a return to the probe after
# acceptance is failure.
#
# The hart must have what the boot harness runs with: landing pads and
# shadow stacks. QEMU has them from 9.2. RV64_QEMU names the emulator to
# use; EMBEDDED_SWIFTC names the swift.org toolchain compiler when the
# `swiftc` on PATH cannot build freestanding Embedded Swift. Without QEMU
# or such a hart the probe reports that it did not run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}
machine=virt,aia=aplic-imsic
cpu=rv64,h=on,v=on,sstc=on,smaia=on,ssaia=on,zicfilp=on,zicfiss=on,zimop=on,zcmop=on

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 system power port: NOT RUN, no $qemu"
  exit 0
fi
if ! "$qemu" -machine "$machine" -cpu "$cpu" -accel tcg -nodefaults -nographic \
  -monitor none -serial none -bios none -S </dev/null >/dev/null 2>&1 &
then :; fi
probe=$!
sleep 1
if kill -0 "$probe" 2>/dev/null; then
  kill "$probe" 2>/dev/null || true
  wait "$probe" 2>/dev/null || true
else
  wait "$probe" 2>/dev/null || true
  echo "rv64 system power port: NOT RUN, $("$qemu" --version | head -n 1) has no hart with Zicfilp and Zicfiss; set RV64_QEMU to one that does (9.2 or later)"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

run_probe() { # image, log name, expected marker, label
  set +e
  timeout 60s "$qemu" \
    -machine "$machine" -cpu "$cpu" -accel tcg -smp 1 -m 256M -nodefaults -nographic \
    -serial stdio -monitor none -icount shift=0 \
    -bios "$out/firmware.elf" -kernel "$1" \
    >"$out/$2" 2>&1
  status=$?
  set -e
  cat "$out/$2"
  if [ "$status" -ne 0 ]; then
    echo "qemu rv64 system power probe ($4) exited with status $status" >&2
    exit 1
  fi
  grep -Fx "$3" "$out/$2" >/dev/null
}

run_probe "$out/rv64-system-power-off-probe.elf" \
  poweroff.log RV64-POWER-OFF-ACCEPTED power-off
run_probe "$out/rv64-system-power-restart-probe.elf" \
  restart.log RV64-POWER-RESET-ACCEPTED restart

echo "rv64 system power port: SBI SRST probing, refusal decoding, exact shutdown/cold-reboot requests and terminal non-return passed"

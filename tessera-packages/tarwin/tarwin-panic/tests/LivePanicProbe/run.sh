#!/bin/sh
# Run the panic sequence, the lockup detectors and the hardware watchdog on
# a four-CPU machine across warm resets (see Probe.swift): on QEMU's
# sbsa-ref (aarch64: GICv3 pseudo-NMI, Arm generic watchdog), on QEMU's
# q35 (x64: local APIC NMI, the chipset's TCO watchdog through a Watchdog
# Action Table) and on QEMU's virt (rv64: a stop the machine-mode firmware
# forces into the supervisor, a 6300ESB watchdog through a Watchdog Action
# Table). The instruction counter drives each machine's clock, so
# the 10 s, 20 s and 30 s intervals are the machine's own time and do not
# depend on host load.
#
#   run.sh [aarch64|x64|rv64]...      (all three when none is named)
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

[ $# -gt 0 ] || set -- aarch64 x64 rv64
for arch in "$@"; do
  mkdir "$out/$arch"
  sh "$here/build.sh" "$arch" "$out/$arch"

  set +e
  case $arch in
    aarch64)
      timeout 600s qemu-system-aarch64 \
        -machine sbsa-ref -accel tcg -smp 4 -m 1G -nodefaults -nographic \
        -serial none -monitor none -kernel "$out/$arch/live-panic-probe.elf" \
        -icount shift=10,sleep=off \
        -semihosting-config enable=on,target=native \
        >"$out/$arch/qemu.log" 2>&1
      status=$? ;;
    x64)
      # The probe is the machine's firmware. It prints through the debug
      # console and leaves through the debug exit device, whose status is
      # twice the probe's plus one.
      # The chipset is strapped to
      # let its watchdog reset the machine, which QEMU's is not by default.
      timeout 600s qemu-system-x86_64 \
        -machine q35 -cpu max -accel tcg -smp 4 -m 256M -nodefaults -nographic \
        -serial none -monitor none -bios "$out/$arch/live-panic-probe.rom" \
        -icount shift=10,sleep=off -global ICH9-LPC.noreboot=false \
        -chardev stdio,id=probe -device isa-debugcon,iobase=0xe9,chardev=probe \
        -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
        >"$out/$arch/qemu.log" 2>&1
      status=$?
      [ "$status" -eq 1 ] && status=0 ;;
    rv64)
      # The probe's image is the machine's firmware: a machine-mode shim
      # under the supervisor-mode probe. It prints through the UART and
      # leaves through the test device.
      timeout 600s qemu-system-riscv64 \
        -machine virt -cpu rv64 -accel tcg -smp 4 -m 256M -nodefaults \
        -display none -monitor none -serial stdio \
        -bios "$out/$arch/live-panic-probe.elf" \
        -icount shift=10,sleep=off -device i6300esb,addr=1 \
        >"$out/$arch/qemu.log" 2>&1
      status=$? ;;
    *) echo "usage: run.sh [aarch64|x64|rv64]..." >&2; exit 2 ;;
  esac
  set -e
  cat "$out/$arch/qemu.log"
  if [ "$status" -ne 0 ]; then
    echo "qemu live panic probe ($arch) exited with status $status" >&2
    exit 1
  fi
  grep -Fx 'TARWIN-PANIC-LIVE' "$out/$arch/qemu.log" >/dev/null

  echo "$arch live panic: lockup and stack-guard panics, records across warm reset and watchdog reset passed"
done

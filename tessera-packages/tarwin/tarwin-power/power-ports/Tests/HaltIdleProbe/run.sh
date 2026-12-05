#!/bin/sh
# Execute the x64 idle ports that wait for an interrupt (HLT and a
# processor-control port read) on QEMU: nothing waits with interrupts
# unmasked, an early wake ends the pass, the interval timer ends HLT, a
# pending interrupt is not slept through, a port read leaves the interrupt
# pending, and the idle entry path counts the stays, with the registers a
# caller holds kept across each.
#
# It runs on QEMU's own emulation and, where the host allows it, again under
# hardware virtualization, where HLT stops the virtual CPU in the host
# kernel. `X64_QEMU` names the QEMU to use; `EMBEDDED_SWIFTC` names the
# swift.org toolchain compiler when the `swiftc` on PATH cannot build
# freestanding Embedded Swift. Without QEMU the probe reports that it did
# not run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 halt idle: NOT RUN, $qemu is not installed"
  exit 0
fi
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

run() { # name, accelerator arguments
  name=$1; shift
  set +e
  timeout 180s "$qemu" \
    "$@" -smp 1 -m 256 -display none -nodefaults \
    -monitor none -no-reboot -machine q35 \
    -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
    -serial "file:$out/uart-$name" \
    -kernel "$out/halt-idle-probe.elf" \
    >"$out/qemu-$name.log" 2>&1
  status=$?
  set -e
  cat "$out/qemu-$name.log"
  cat "$out/uart-$name" 2>/dev/null || :
  if [ "$status" -ne 33 ]; then
    echo "qemu halt idle probe ($name) exited with status $status" >&2
    exit 1
  fi
  grep -Fx 'X64-HALT-IDLE' "$out/uart-$name" >/dev/null
}

run emulated -accel tcg -cpu max
if [ -w /dev/kvm ]; then
  run virtualized -accel kvm -cpu host
  echo "x64 halt idle: passed emulated and under hardware virtualization"
else
  echo "x64 halt idle: passed emulated; under hardware virtualization NOT RUN (no /dev/kvm)"
fi

#!/bin/sh
# Execute x64 control-flow integrity (CET indirect-branch tracking and
# supervisor shadow stacks) through the real kernel entry, vector entry,
# activation primitive and WRSS primitive. QEMU needs a CPU model exposing
# both features; X64_QEMU names the emulator (default: qemu-system-x86_64).
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../compile-queue.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
# KVM on CET hardware is a valid execution machine and uses the host CPU
# exactly. TCG needs a CPU description that enumerates both CET features;
# QEMU versions without their emulation either reject that description or
# fail the probe rather than supplying evidence.
accel=${X64_CONTROL_FLOW_ACCEL:-}
cpu=${X64_CONTROL_FLOW_CPU:-}
if [ -z "$accel" ]; then
  if [ -w /dev/kvm ]; then accel=kvm; else accel=tcg; fi
fi
if [ -z "$cpu" ]; then
  if [ "$accel" = kvm ]; then cpu=host; else cpu=max,+cet-ss,+cet-ibt; fi
fi

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 control-flow integrity: NOT RUN, no $qemu"
  exit 0
fi

# Distinguish an emulator that cannot describe the required CPU from a
# failure of the probe itself. A stopped QEMU stays alive until killed.
set +e
"$qemu" -machine q35 -cpu "$cpu" -accel "$accel" -nodefaults -display none \
  -monitor none -serial none -S </dev/null >/dev/null 2>&1 &
probe=$!
set -e
sleep 1
if kill -0 "$probe" 2>/dev/null; then
  kill "$probe" 2>/dev/null || true
  wait "$probe" 2>/dev/null || true
else
  wait "$probe" 2>/dev/null || true
  echo "x64 control-flow integrity: NOT RUN, $("$qemu" --version | head -n 1) cannot describe the CET CPU; use CET hardware with KVM or set X64_QEMU/X64_CONTROL_FLOW_CPU"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$here/Boot.S" -o "$out/Boot.o"
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
x64_swiftq_compile ld.lld -T "$here/probe.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/control-flow-probe.elf"

set +e
timeout 20s "$qemu" \
  -accel "$accel" -cpu "$cpu" -smp 1 -m 128 -display none -nodefaults -monitor none -no-reboot \
  -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/control-flow-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :

if grep -Fx 'X64-CONTROL-FLOW-ABSENT' "$out/uart" >/dev/null 2>&1; then
  echo "x64 control-flow integrity: NOT RUN, this CPU has no supervisor CET shadow stacks and IBT"
  exit 0
fi
if [ "$status" -ne 33 ]; then
  echo "qemu control-flow probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-CONTROL-FLOW-INTEGRITY' "$out/uart" >/dev/null
if grep -Fq 'X64-CONTROL-FLOW-FAIL' "$out/uart"; then
  echo "x64 control-flow probe reported failure" >&2
  exit 1
fi

echo "x64 control-flow integrity: kernel enablement, ENDBR violation, forged return, shadow-page permission and WRSS passed"

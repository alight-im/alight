#!/bin/sh
# Execute the exact APX extended x64 machine-context switch in QEMU. Positive
# evidence needs a processor model with APX_F and XSAVE component 19; otherwise
# the guest prints a bounded absence marker and this script does not claim the
# execution evidence. On a positive machine the process-boundary extended form
# is exercised as well where IBPB is enumerated.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../compile-queue.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
accel=${TARWIN_X64_PROBE_ACCEL:-tcg}
cpu=${X64_APX_CONTEXT_CPU:-max,+apxf}
if [ -z "${TARWIN_X64_PROBE_ACCEL:-}" ] && [ -w /dev/kvm ]; then
  accel=kvm
fi
[ "$accel" = kvm ] && cpu=host

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 APX context switch: NOT RUN, no $qemu"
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
  echo "x64 APX context switch: NOT RUN, $("$qemu" --version | head -n 1) cannot describe the APX CPU"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$here/Boot.S" -o "$out/Boot.o"
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
x64_swiftq_compile ld.lld -T "$here/probe.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/apx-context-probe.elf"

set +e
timeout 15s "$qemu" \
  -accel "$accel" -cpu "$cpu" -smp 1 -m 128 -display none -nodefaults -monitor none -no-reboot \
  -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/apx-context-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :

# isa-debug-exit returns ((value << 1) | 1): 0x10 is 33 both on the pass
# path and on the bounded no-feature path; the serial marker distinguishes them.
if [ "$status" -ne 33 ]; then
  echo "qemu APX-context probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'X64-APX-CONTEXT-EXACT' "$out/uart" >/dev/null; then
  if grep -Fx 'X64-PROCESS-APX-CONTEXT-EXACT' "$out/uart" >/dev/null; then
    echo "x64 APX context: complete eager and process-boundary R16...R31 ping-pongs passed ($accel)"
    exit 0
  fi
  if grep -Fx 'X64-PROCESS-APX-CONTEXT-ABSENT' "$out/uart" >/dev/null; then
    echo "x64 APX context: complete eager R16...R31 ping-pong passed; IBPB absent, process-boundary execution not claimed ($accel)"
    exit 0
  fi
  echo "x64 APX-context probe reported neither process-boundary pass nor bounded absence" >&2
  exit 1
fi
if grep -Fx 'X64-APX-CONTEXT-ABSENT' "$out/uart" >/dev/null; then
  echo "x64 APX context: APX XSAVE evidence absent on this processor model; positive execution not claimed"
  exit 0
fi
echo "x64 APX-context probe reported neither pass nor bounded absence" >&2
exit 1

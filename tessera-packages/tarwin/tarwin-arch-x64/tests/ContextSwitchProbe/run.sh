#!/bin/sh
# Execute the exact x64 machine-context object in a real two-context
# ping-pong that carries every YMM register and the x87/SSE control words.
# On x86_64 Linux the ordinary primitive's non-CET path can run
# directly because it uses only user-visible architectural operations. Other
# development hosts run the same object in a bare-metal QEMU machine, again
# without replacing privileged assembly with a model.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

mode=${X64_CONTEXT_SWITCH_MODE:-}
if [ -z "$mode" ]; then
  if [ "$(uname -s)" = Linux ] && [ "$(uname -m)" = x86_64 ]; then
    mode=host
  else
    mode=qemu
  fi
fi

if [ "$mode" = host ]; then
  clang --target=x86_64-unknown-elf -ffreestanding -c \
    "$here/Probe.S" -o "$out/Probe.o"
  clang --target=x86_64-unknown-elf -ffreestanding -c \
    "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
  ld.lld "$out/Probe.o" "$out/Entry.o" -o "$out/context-switch-probe"

  set +e
  "$out/context-switch-probe" >"$out/probe.log" 2>&1
  status=$?
  set -e
  cat "$out/probe.log"
  if [ "$status" -ne 0 ]; then
    echo "x64 context-switch probe exited with status $status" >&2
    exit 1
  fi
  grep -Fx 'X64-CONTEXT-SWITCH-EXACT' "$out/probe.log" >/dev/null

  echo "x64 machine context: exact two-context ping-pong passed (host)"
  exit 0
fi

if [ "$mode" != qemu ]; then
  echo "x64 context switch: unknown mode $mode (expected host or qemu)" >&2
  exit 2
fi

qemu=${X64_QEMU:-qemu-system-x86_64}
accel=${TARWIN_X64_PROBE_ACCEL:-tcg}
cpu=Cascadelake-Server
if [ -z "${TARWIN_X64_PROBE_ACCEL:-}" ] && [ -w /dev/kvm ]; then
  accel=kvm
fi
[ "$accel" = kvm ] && cpu=host

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 context switch: NOT RUN, no $qemu"
  exit 0
fi

clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$here/Boot.S" -o "$out/Boot.o"
clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
ld.lld -T "$here/probe.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/context-switch-probe.elf"

set +e
timeout 10s "$qemu" \
  -accel "$accel" -cpu "$cpu" -smp 1 -m 128 -display none -nodefaults -monitor none -no-reboot \
  -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/context-switch-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :

# isa-debug-exit returns ((value << 1) | 1): 0x10 is 33 on the pass path.
if [ "$status" -ne 33 ]; then
  echo "qemu context-switch probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-CONTEXT-SWITCH-EXACT' "$out/uart" >/dev/null
if grep -Eq 'X64-CONTEXT-SWITCH-MISMATCH|X64-CONTEXT-SWITCH-HARNESS-FAILED' "$out/uart"; then
  echo "x64 context-switch probe reported failure" >&2
  exit 1
fi

echo "x64 machine context: exact two-context ping-pong passed (qemu/$accel)"

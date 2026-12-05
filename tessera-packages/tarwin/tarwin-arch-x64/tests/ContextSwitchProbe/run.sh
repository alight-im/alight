#!/bin/sh
# Execute the exact x64 machine-context object in a real two-context
# ping-pong that carries every YMM register and the x87/SSE control words.
# The QEMU machine additionally executes the privileged process-boundary form
# where IBPB is enumerated. On x86_64 Linux the ordinary primitive's non-CET
# path can run directly because it uses only user-visible architectural
# operations. Other development hosts run the same object in a bare-metal QEMU
# machine, again without replacing privileged assembly with a model.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../compile-queue.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

requested_mode=${X64_CONTEXT_SWITCH_MODE:-}
mode=$requested_mode
if [ -z "$mode" ]; then
  if [ "$(uname -s)" = Linux ] && [ "$(uname -m)" = x86_64 ]; then
    mode=host
  else
    mode=qemu
  fi
fi

if [ "$mode" = host ]; then
  x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
    "$here/Probe.S" -o "$out/Probe.o"
  x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
    "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
  x64_swiftq_compile ld.lld "$out/Probe.o" "$out/Entry.o" -o "$out/context-switch-probe"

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
  # An explicitly requested host run stops here: WRMSR is privileged, so the
  # process-boundary form cannot execute in Linux user mode. In automatic mode
  # continue into QEMU when it is available and collect the privileged evidence
  # rather than letting the fast host path hide that coverage.
  if [ -n "$requested_mode" ]; then
    exit 0
  fi
  mode=qemu
fi

if [ "$mode" != qemu ]; then
  echo "x64 context switch: unknown mode $mode (expected host or qemu)" >&2
  exit 2
fi

qemu=${X64_QEMU:-qemu-system-x86_64}
accel=${TARWIN_X64_PROBE_ACCEL:-tcg}
cpu=${X64_CONTEXT_SWITCH_CPU:-Cascadelake-Server,+ibpb}
if [ -z "${TARWIN_X64_PROBE_ACCEL:-}" ] && [ -w /dev/kvm ]; then
  accel=kvm
fi
[ "$accel" = kvm ] && cpu=host

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 context switch: privileged QEMU process-boundary probe NOT RUN, no $qemu"
  exit 0
fi

x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$here/Boot.S" -o "$out/Boot.o"
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
x64_swiftq_compile ld.lld -T "$here/probe.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/context-switch-probe.elf"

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
if grep -Eq 'X64-CONTEXT-SWITCH-MISMATCH|X64-CONTEXT-SWITCH-HARNESS-FAILED' "$out/uart"; then
  echo "x64 context-switch probe reported failure" >&2
  exit 1
fi
if ! grep -Fx 'X64-CONTEXT-SWITCH-EXACT' "$out/uart" >/dev/null; then
  echo "x64 context-switch probe did not complete the ordinary ping-pong" >&2
  exit 1
fi
if grep -Fx 'X64-PROCESS-CONTEXT-EXACT' "$out/uart" >/dev/null; then
  echo "x64 machine context: ordinary and process-boundary two-context ping-pongs passed (qemu/$accel)"
  exit 0
fi
if grep -Fx 'X64-PROCESS-CONTEXT-ABSENT' "$out/uart" >/dev/null; then
  echo "x64 machine context: ordinary ping-pong passed; IBPB absent, process-boundary execution not claimed (qemu/$accel)"
  exit 0
fi
echo "x64 context-switch probe reported neither process-boundary pass nor bounded absence" >&2
exit 1

#!/bin/sh
# Execute the x64 user timestamp-counter access probe on QEMU. The measured
# image runs the architecture package's live CPUID evidence decode and exact
# CR4.TSD publication in Embedded Swift, then proves through the production
# user/syscall/exception entries that ring-3 RDTSC traps while closed, retires
# while granted and traps again after revocation. A processor without the
# architectural counter or invariant-counter evidence reports the probe's own
# bounded absence marker rather than failing.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 user counter: NOT RUN, $qemu is not installed"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
sh "$here/build.sh" "$out"

if [ -w /dev/kvm ]; then
  accel="-accel kvm -cpu host"
else
  accel="-accel tcg -cpu max"
fi

set +e
# shellcheck disable=SC2086
timeout 30s "$qemu" \
  $accel -smp 1 -m 128 -display none -nodefaults -monitor none -no-reboot \
  -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/user-counter-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :

if grep -Fx 'X64-USER-COUNTER-ABSENT' "$out/uart" >/dev/null 2>&1; then
  echo "x64 user counter: NOT RUN, timestamp or invariant-counter evidence is absent"
  exit 0
fi

# isa-debug-exit returns ((value << 1) | 1): 0x10 is 33 on the pass path.
if [ "$status" -ne 33 ]; then
  echo "qemu user-counter probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-USER-COUNTER' "$out/uart" >/dev/null
if grep -Fq 'FAIL ' "$out/uart"; then
  echo "x64 user-counter probe reported failure" >&2
  exit 1
fi

echo "x64 user counter: closed trap, exact grant execution, revocation trap and CR4 ownership preservation passed"

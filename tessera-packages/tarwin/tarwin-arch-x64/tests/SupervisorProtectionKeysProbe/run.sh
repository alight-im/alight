#!/bin/sh
# Execute x64 supervisor protection keys through a real keyed supervisor leaf,
# IA32_PKRS writes and the real x64 exception-entry/frame-return objects in
# QEMU. The harness supplies only composition-owned machine state; the measured
# behavior is write-disable and access-disable enforcement plus the exact
# gated-writer key-opening shape. X64_QEMU names the emulator.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../compile-queue.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
accel=${TARWIN_X64_PROBE_ACCEL:-tcg}
cpu=${X64_SUPERVISOR_KEYS_CPU:-max,+pks}
if [ -z "${TARWIN_X64_PROBE_ACCEL:-}" ] && [ -w /dev/kvm ]; then
  accel=kvm
fi
[ "$accel" = kvm ] && cpu=host

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 supervisor protection keys: NOT RUN, no $qemu"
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
  echo "x64 supervisor protection keys: NOT RUN, $("$qemu" --version | head -n 1) cannot describe the PKS CPU"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$here/Boot.S" -o "$out/Boot.o"
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
x64_swiftq_compile ld.lld -T "$here/probe.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/supervisor-keys-probe.elf"

set +e
timeout 10s "$qemu" \
  -accel "$accel" -cpu "$cpu" -smp 1 -m 128 -display none -nodefaults -monitor none -no-reboot \
  -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/supervisor-keys-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :

# isa-debug-exit returns ((value << 1) | 1): 0x10 is 33 on the pass path.
if grep -Fx 'X64-SUPERVISOR-KEYS-ABSENT' "$out/uart" >/dev/null 2>&1; then
  echo "x64 supervisor protection keys: NOT RUN, this CPU has no PKS"
  exit 0
fi
if [ "$status" -ne 33 ]; then
  echo "qemu supervisor-protection-keys probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-SUPERVISOR-KEYS-PASS' "$out/uart" >/dev/null
if grep -Fq 'X64-SUPERVISOR-KEYS-FAIL' "$out/uart"; then
  echo "x64 supervisor-protection-keys probe reported failure" >&2
  exit 1
fi

echo "x64 supervisor protection keys: keyed leaf, write/access disable, exact faults and key-opening preservation passed ($accel)"

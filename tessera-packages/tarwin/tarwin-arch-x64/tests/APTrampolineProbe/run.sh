#!/bin/sh
# Execute the production x64 AP trampoline on QEMU with two CPUs. Positive
# evidence needs a processor model with x2APIC, supervisor shadow stacks and
# indirect-branch tracking; otherwise the guest itself prints the absent
# marker and this script does not claim the execution evidence.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 AP trampoline: NOT RUN, no $qemu"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
sh "$here/build.sh" "$out"

# KVM on CET hardware uses the host CPU exactly. TCG needs a CPU description
# that enumerates both CET mechanisms; a QEMU version without their emulation
# is non-evidence, like hardware without them.
accel=${X64_AP_TRAMPOLINE_ACCEL:-}
cpu=${X64_AP_TRAMPOLINE_CPU:-}
if [ -z "$accel" ]; then
  if [ -w /dev/kvm ]; then accel=kvm; else accel=tcg; fi
fi
if [ -z "$cpu" ]; then
  if [ "$accel" = kvm ]; then cpu=host; else cpu='max,+x2apic,+cet-ss,+cet-ibt'; fi
fi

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
  echo "x64 production AP trampoline: NOT RUN, $("$qemu" --version | head -n 1) cannot describe the CET CPU"
  exit 0
fi

set +e
timeout 180s "$qemu" \
  -accel "$accel" -cpu "$cpu" -smp 2 -m 128 -display none -nodefaults \
  -monitor none -no-reboot -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/ap-trampoline-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :

if [ "$status" -ne 33 ]; then
  echo "qemu AP-trampoline probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'X64-AP-TRAMPOLINE' "$out/uart" >/dev/null; then
  echo "x64 production AP trampoline: real-mode entry, long-mode transition, CET activation, per-CPU publication and upper-half handoff passed ($accel)"
  exit 0
fi
if grep -Fx 'X64-AP-TRAMPOLINE-ABSENT' "$out/uart" >/dev/null; then
  echo "x64 production AP trampoline: CET or x2APIC absent on this processor model; positive execution not claimed"
  exit 0
fi
echo "x64 AP-trampoline probe reported neither pass nor bounded absence" >&2
exit 1

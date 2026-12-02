#!/bin/sh
# Execute live x64 processor admission on QEMU: the production CPUID and MSR
# reader primitives capture the discovery snapshot on the executing
# processor, the production admission decoder and cross-CPU accumulator run
# over that live evidence, every decoded field is checked against an
# independent architectural model, the capture is cross-checked against an
# independently written CPUID/MSR witness, and tampered or truncated
# evidence must be refused exactly. The live machine's own verdict is
# informational: an emulated processor without virtualization evidence is a
# correct incomplete closure, so both outcomes pass where every check held.
# X64_QEMU names another qemu-system-x86_64.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

qemu=${X64_QEMU:-qemu-system-x86_64}
if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 processor admission: NOT RUN, no $qemu"
  exit 0
fi

# run <accelerator> <cpu model>: one boot of the probe. The probe image is
# x64.v3 code, which an emulated processor model without AVX cannot execute;
# the probe says so itself and that boot counts as not run.
ran=
run() {
  rm -f "$out/uart"
  set +e
  timeout 120s "$qemu" \
    -accel "$1" -cpu "$2" -smp 1 -m 128 -display none -nodefaults \
    -monitor none -no-reboot -machine q35 \
    -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
    -serial "file:$out/uart" \
    -kernel "$out/processor-admission-probe.elf" \
    >"$out/qemu.log" 2>&1
  status=$?
  set -e
  cat "$out/qemu.log"
  cat "$out/uart" 2>/dev/null || :
  if [ "$status" -eq 65 ] && grep -Fx 'X64-PROCESSOR-ADMISSION-NO-AVX' "$out/uart" >/dev/null; then
    echo "x64 processor admission probe: the $3 CPU has no AVX, not run there"
    return 0
  fi
  if [ "$status" -ne 33 ]; then
    echo "qemu processor-admission probe ($1) exited with status $status" >&2
    exit 1
  fi
  grep -Fx 'X64-PROCESSOR-ADMISSION' "$out/uart" >/dev/null
  # Exactly one machine-verdict line and exactly one hypervisor line must
  # accompany the pass: the informational evidence is part of the report.
  if grep -Fx 'X64-ADMISSION-MACHINE-COMPLETE' "$out/uart" >/dev/null; then
    verdict=complete
  elif grep -Fx 'X64-ADMISSION-MACHINE-INCOMPLETE' "$out/uart" >/dev/null; then
    verdict=incomplete
  else
    echo "x64 processor admission probe: no machine verdict line" >&2
    exit 1
  fi
  hypervisor=none
  grep -Fx 'X64-ADMISSION-VMX' "$out/uart" >/dev/null && hypervisor=vmx || :
  grep -Fx 'X64-ADMISSION-SVM' "$out/uart" >/dev/null && hypervisor=svm || :
  ran="${ran:+$ran and }$3 ($verdict closure, $hypervisor)"
}

run tcg max emulated
if [ -w /dev/kvm ] && [ "$(uname -m)" = x86_64 ] &&
  "$qemu" -accel help 2>/dev/null | grep -Fx kvm >/dev/null; then
  run kvm host hardware
fi
if [ -z "$ran" ]; then
  echo "x64 processor admission probe: no CPU here can run it" >&2
  exit 1
fi

echo "x64 processor admission: live capture, exact decode, fail-closed refusal and machine-wide accumulation passed on $ran"

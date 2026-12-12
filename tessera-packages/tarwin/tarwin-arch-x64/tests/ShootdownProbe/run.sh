#!/bin/sh
# Execute Tarwin's x64 cross-CPU translation invalidation on QEMU with two
# CPUs: an edit invalidated on one CPU only is still read stale by the
# other, and the shootdown (a kcore remote call sent as an IPI) brings it
# current for frame changes, permission downgrades and unmaps, also for
# translations kept under a PCID that is not installed, on a processor that
# has PCIDs (the host's, through hardware virtualization; an emulated one
# may not). On a CPU advertising INVLPGB and TLBSYNC the same boot also
# proves broadcast invalidation with no remote-call IPI; a CPU without that
# optional pair is explicit missing broadcast evidence, not a failure.
# X64_QEMU names another qemu-system-x86_64.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

qemu=${X64_QEMU:-qemu-system-x86_64}

# run <accelerator> <cpu model>: one boot of the probe. The probe image is
# x64.v3 code, which an emulator whose processor model has no AVX cannot
# execute; the probe says so itself and that boot counts as not run.
ran=
pcids=
invlpgb=
run() {
  rm -f "$out/uart"
  set +e
  timeout 300s "$qemu" \
    -accel "$1" -cpu "$2" -smp 2 -m 256 -display none -nodefaults \
    -monitor none -no-reboot -machine q35 \
    -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
    -serial "file:$out/uart" \
    -kernel "$out/shootdown-probe.elf" \
    >"$out/qemu.log" 2>&1
  status=$?
  set -e
  cat "$out/qemu.log"
  cat "$out/uart" 2>/dev/null || :
  if [ "$status" -eq 65 ] && grep -Fx 'X64-SHOOTDOWN-NO-AVX' "$out/uart" >/dev/null; then
    echo "x64 shootdown probe: the $3 CPU has no AVX, not run there"
    return 0
  fi
  if [ "$status" -ne 33 ]; then
    echo "qemu shootdown probe ($1) exited with status $status" >&2
    exit 1
  fi
  grep -Fx 'X64-SHOOTDOWN' "$out/uart" >/dev/null
  ran="${ran:+$ran and }$3"
  if grep -Fx 'X64-SHOOTDOWN-PCIDS' "$out/uart" >/dev/null; then pcids=$3; fi
  if grep -Fx 'X64-SHOOTDOWN-INVLPGB' "$out/uart" >/dev/null; then invlpgb=$3; fi
}

# Each emulated CPU has its own thread and translation cache; the host's
# CPUs keep translations in hardware.
run tcg,thread=multi max emulated
if [ -w /dev/kvm ] && [ "$(uname -m)" = x86_64 ] &&
  "$qemu" -accel help 2>/dev/null | grep -Fx kvm >/dev/null; then
  run kvm host hardware
fi
if [ -z "$ran" ]; then
  echo "x64 shootdown probe: no CPU here can run it" >&2
  exit 1
fi

echo "x64 cross-CPU invalidation: stale control and shootdown by remote-call IPI on two CPUs passed ($ran CPUs)"
case $pcids in
  "") echo "x64 shootdown of a PCID that is not installed: no CPU with PCIDs to run it on" ;;
  *) echo "x64 shootdown of a PCID that is not installed passed ($pcids CPU)" ;;
esac
case $invlpgb in
  "") echo "x64 INVLPGB/TLBSYNC broadcast shootdown: no CPU with broadcast invalidation to run it on" ;;
  *) echo "x64 INVLPGB/TLBSYNC broadcast shootdown passed ($invlpgb CPU)" ;;
esac

#!/bin/sh
# Execute Tarwin's rv64 cross-hart translation invalidation on a two-hart
# QEMU machine: an edit fenced on one hart only is still read stale by the
# other, and the shootdown (a kcore remote call sent as an IPI) brings it
# current for frame changes, permission downgrades and unmaps, also under
# an ASID the hart does not have installed. Run with SFENCE.VMA and, where
# the emulator has Svinval, with SINVAL.VMA. The IPI probe's machine-mode
# firmware supplies the interrupt files and the HSM calls the emulator
# lacks. RV64_QEMU names another qemu-system-riscv64.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
qemu=${RV64_QEMU:-qemu-system-riscv64}

sh "$here/build.sh" "$out"

# run <cpu model> <image>: one boot of the probe.
run() {
  set +e
  timeout 300s "$qemu" \
    -machine spike -cpu "$1" -accel tcg -smp 2 -m 256M -nodefaults -nographic \
    -serial stdio -monitor none -bios "$out/shootdown-monitor.elf" \
    -kernel "$out/$2.elf" >"$out/qemu.log" 2>&1
  status=$?
  set -e
  cat "$out/qemu.log"
  if [ "$status" -ne 0 ]; then
    echo "qemu shootdown probe ($2) exited with status $status" >&2
    exit 1
  fi
  grep -Fx 'RV64-SHOOTDOWN' "$out/qemu.log" >/dev/null
}

run rv64 ShootdownProbe
echo "rv64 cross-hart invalidation: stale control, shootdown by remote-call IPI, ASID cases passed (SFENCE.VMA)"
# A QEMU without the extension refuses the property before it starts a hart.
set +e
timeout 5s "$qemu" -machine none -cpu rv64,svinval=on -nodefaults -display none \
  -monitor none -S </dev/null >/dev/null 2>&1
accepted=$?
set -e
# Accepted, the stopped machine runs until the timeout ends it.
if [ "$accepted" -eq 124 ]; then
  run rv64,svinval=on ShootdownProbeSvinval
  echo "rv64 cross-hart invalidation with SINVAL.VMA passed"
else
  echo "rv64 cross-hart invalidation with SINVAL.VMA: this QEMU has no Svinval, not run"
fi

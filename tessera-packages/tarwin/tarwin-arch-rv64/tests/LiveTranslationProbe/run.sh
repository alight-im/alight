#!/bin/sh
# Execute the rv64 translation code on QEMU's page-table walker in both
# supported walk regimes: build the kernel root and its direct map, move the
# boot hart from satp = 0 onto it through the transition root, and edit a live
# user root, including a replicated sixteen-entry Svnapot 64 KiB mapping
# whose every 4 KiB page is walked to its own physical frame. The Sv57
# image proves the same behavior at a low-half user address Sv48 cannot
# name, with a nonzero index at every walk level. The package's Swift runs
# compiled as kernel code is.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 live translation: NOT RUN, no $qemu"
  exit 0
fi
"$qemu" -machine virt -cpu rv64,svnapot=on -accel tcg -nodefaults -nographic \
  -monitor none -serial none -S </dev/null >/dev/null 2>&1 &
probe=$!
sleep 1
if kill -0 "$probe" 2>/dev/null; then
  kill "$probe" 2>/dev/null || true
  wait "$probe" 2>/dev/null || true
else
  wait "$probe" 2>/dev/null || true
  echo "rv64 live translation: NOT RUN, $("$qemu" --version | head -n 1) has no svnapot CPU property"
  exit 0
fi

sh "$here/build.sh" "$out"

set +e
timeout 120s "$qemu" \
  -machine virt -cpu rv64,svnapot=on -accel tcg -smp 1 -m 2048M -nodefaults -nographic \
  -serial stdio -monitor none -kernel "$out/live-translation-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu live-translation probe exited with status $status" >&2
  exit 1
fi
# OpenSBI's console ends every line it is given with a carriage return too.
tr -d '\r' <"$out/qemu.log" | grep -Fx 'RV64-LIVE-TRANSLATION' >/dev/null

echo "rv64 live translation: kernel root, direct map, translation switch, Svnapot walk and live edits passed"
if tr -d '\r' <"$out/qemu.log" | grep -Fx 'RV64-ASID-SWITCHES' >/dev/null; then
  echo "rv64 ASID switches under the generation allocator passed"
else
  echo "rv64 ASID switches: the hart implements no ASIDs; switches without them passed"
fi

sv57cpu=rv64,sv57=on,svnapot=on
"$qemu" -machine virt -cpu "$sv57cpu" -accel tcg -nodefaults -nographic \
  -monitor none -serial none -S </dev/null >/dev/null 2>&1 &
probe=$!
sleep 1
if kill -0 "$probe" 2>/dev/null; then
  kill "$probe" 2>/dev/null || true
  wait "$probe" 2>/dev/null || true
else
  wait "$probe" 2>/dev/null || true
  echo "rv64 Sv57 translation: NOT RUN, $("$qemu" --version | head -n 1) has no sv57 CPU property"
  exit 0
fi

set +e
timeout 120s "$qemu" \
  -machine virt -cpu "$sv57cpu" -accel tcg -smp 1 -m 2048M -nodefaults -nographic \
  -serial stdio -monitor none -kernel "$out/live-translation-probe-sv57.elf" \
  >"$out/qemu-sv57.log" 2>&1
status=$?
set -e
cat "$out/qemu-sv57.log"
if [ "$status" -ne 0 ]; then
  echo "qemu Sv57 live-translation probe exited with status $status" >&2
  exit 1
fi
tr -d '\r' <"$out/qemu-sv57.log" | grep -Fx 'RV64-SV57-TRANSLATION' >/dev/null

echo "rv64 Sv57 translation: five-level kernel boot, high user walk, Svnapot walk and live edits passed"
if tr -d '\r' <"$out/qemu-sv57.log" | grep -Fx 'RV64-ASID-SWITCHES' >/dev/null; then
  echo "rv64 Sv57 ASID switches under the generation allocator passed"
else
  echo "rv64 Sv57 ASID switches: the hart implements no ASIDs; switches without them passed"
fi

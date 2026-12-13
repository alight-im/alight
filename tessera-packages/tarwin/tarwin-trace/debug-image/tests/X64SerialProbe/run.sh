#!/bin/sh
# Execute the debug serial probe on QEMU's q35 machine (Tarwin section
# 28.5): the debug image's polled 16550 serial driver and production
# debugger byte pump carry a real remote-protocol session against the host
# debugger over the machine's first serial port, which QEMU serves on a
# host port. The host negotiates features, reads and writes exact
# registers and memory both ways in hexadecimal and binary form,
# requires exact memory-search, memory-checksum and breakpoint-mutation
# evidence and exact thread-inventory, selection, halt-reason and
# per-thread register evidence and exact monitor-console and
# per-processor attribute evidence and exact chunked
# query-transfer, memory-map, region-info and JSON inventory
# evidence, is refused exactly out of range and
# detaches. A serial
# line has no handshake, checksum or retransmission of its own, so
# every framing, checksum and acknowledgement rule exercised is the
# byte pump's alone.
#
# X64_QEMU names the emulator to use; EMBEDDED_SWIFTC names the swift.org
# toolchain compiler when the `swiftc` on PATH cannot build freestanding
# Embedded Swift. Without QEMU or such a compiler the probe reports that it
# did not run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 debug serial: NOT RUN, no $qemu"
  exit 0
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "x64 debug serial: NOT RUN, no python3 for the host peer"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

if ! sh "$here/build.sh" "$out" >"$out/build.log" 2>&1; then
  cat "$out/build.log" >&2
  exit 1
fi

port=$(python3 -c '
import socket
probe = socket.socket()
probe.bind(("127.0.0.1", 0))
print(probe.getsockname()[1])
probe.close()
')

set +e
timeout 150s "$qemu" \
  -machine q35 -cpu max -accel tcg -icount shift=0 -smp 1 -m 256M \
  -nodefaults -nographic -monitor none \
  -serial tcp:127.0.0.1:$port,server=on,wait=off \
  -kernel "$out/serial-probe.elf" \
  -chardev stdio,id=probe -device isa-debugcon,iobase=0xe9,chardev=probe \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  >"$out/qemu.log" 2>&1 &
machine=$!
set -e

sleep 2
if ! python3 "$here/peer.py" "$port" >"$out/peer.log" 2>&1; then
  cat "$out/peer.log" >&2
  cat "$out/qemu.log" >&2 || true
  kill "$machine" 2>/dev/null || true
  wait "$machine" 2>/dev/null || true
  echo "x64 debug serial: the host debugger did not see the exact session" >&2
  exit 1
fi
cat "$out/peer.log"

set +e
wait "$machine"
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 33 ]; then
  echo "qemu x64 debug serial probe exited with status $status" >&2
  exit 1
fi
if ! grep -Fx 'X64-DEBUG-SERIAL' "$out/qemu.log" >/dev/null; then
  echo "x64 debug serial: the probe did not pass on the machine" >&2
  exit 1
fi

echo "x64 debug serial: an exact remote-protocol register and memory session with detach over the machine's 16550 serial port"

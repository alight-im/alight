#!/bin/sh
# Execute the debug serial probe on QEMU's virt machine (Tarwin section
# 28.5): the debug image's polled PL011 serial driver and production
# debugger byte pump carry a real remote-protocol session against the host
# debugger over the machine's own serial port, which QEMU serves on a host
# port. The host negotiates features, reads and writes exact registers and
# memory both ways in hexadecimal and binary form, requires exact
# memory-search, memory-checksum and breakpoint-mutation evidence and exact
# thread-inventory, selection, halt-reason and per-thread register
# evidence and exact monitor-console and per-processor
# attribute evidence and exact chunked
# query-transfer, memory-map, region-info and JSON inventory
# evidence, is refused exactly out of range and detaches. A serial
# line has no handshake, checksum or retransmission of its own, so every
# framing, checksum and acknowledgement rule exercised is the byte pump's
# alone. The machine's pass evidence is semihosting's, which shares no
# wire with the session.
#
# AARCH64_QEMU names the emulator to use; EMBEDDED_SWIFTC names the
# swift.org toolchain compiler when the `swiftc` on PATH cannot build
# freestanding Embedded Swift. Without QEMU or such a compiler the probe
# reports that it did not run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${AARCH64_QEMU:-qemu-system-aarch64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "aarch64 debug serial: NOT RUN, no $qemu"
  exit 0
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "aarch64 debug serial: NOT RUN, no python3 for the host peer"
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
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -icount shift=0 -smp 1 -m 128M -nodefaults -nographic \
  -serial tcp:127.0.0.1:$port,server=on,wait=off -monitor none \
  -kernel "$out/serial-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1 &
machine=$!
set -e

sleep 2
if ! python3 "$here/peer.py" "$port" >"$out/peer.log" 2>&1; then
  cat "$out/peer.log" >&2
  cat "$out/qemu.log" >&2 || true
  kill "$machine" 2>/dev/null || true
  wait "$machine" 2>/dev/null || true
  echo "aarch64 debug serial: the host debugger did not see the exact session" >&2
  exit 1
fi
cat "$out/peer.log"

set +e
wait "$machine"
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu aarch64 debug serial probe exited with status $status" >&2
  exit 1
fi
if ! grep -Fx 'AARCH64-DEBUG-SERIAL' "$out/qemu.log" >/dev/null; then
  echo "aarch64 debug serial: the probe did not pass on the machine" >&2
  exit 1
fi

echo "aarch64 debug serial: an exact remote-protocol register and memory session with detach over the machine's PL011 serial port"

#!/bin/sh
# Execute the debug serial probe on QEMU's rv64 virt machine (Tarwin
# section 28.5): the debug image's polled 16550 serial driver and
# production debugger byte pump carry a real remote-protocol session
# against the host debugger over the machine's own serial port, which
# QEMU serves on a host port. The host negotiates features, reads and
# writes exact registers and memory both ways in hexadecimal and binary
# form, requires exact memory-search, memory-checksum and
# breakpoint-mutation evidence and exact thread-inventory, selection,
# halt-reason and per-thread register evidence and exact
# monitor-console and per-processor attribute evidence and exact chunked
# query-transfer, memory-map, region-info and JSON inventory
# evidence, is refused exactly out of
# range and detaches; the machine's own pass
# evidence is the last bytes on the same
# wire. A serial line has no handshake, checksum or
# retransmission of its own, so every framing, checksum and
# acknowledgement rule exercised is the byte pump's alone.
#
# RV64_QEMU names the emulator to use; EMBEDDED_SWIFTC names the swift.org
# toolchain compiler when the `swiftc` on PATH cannot build freestanding
# Embedded Swift. Without QEMU or such a compiler the probe reports that it
# did not run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 debug serial: NOT RUN, no $qemu"
  exit 0
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "rv64 debug serial: NOT RUN, no python3 for the host peer"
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
  -machine virt -cpu rv64,zicntr=on -accel tcg -icount shift=0 \
  -smp 1 -m 128M -nodefaults -nographic \
  -serial tcp:127.0.0.1:$port,server=on,wait=off -monitor none \
  -kernel "$out/serial-probe.elf" \
  >"$out/qemu.log" 2>&1 &
machine=$!
set -e

sleep 2
if ! python3 "$here/peer.py" "$port" >"$out/peer.log" 2>&1; then
  cat "$out/peer.log" >&2
  cat "$out/qemu.log" >&2 || true
  kill "$machine" 2>/dev/null || true
  wait "$machine" 2>/dev/null || true
  echo "rv64 debug serial: the host debugger did not see the exact session" >&2
  exit 1
fi
cat "$out/peer.log"

set +e
wait "$machine"
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu rv64 debug serial probe exited with status $status" >&2
  exit 1
fi

echo "rv64 debug serial: an exact remote-protocol register and memory session with detach over the machine's 16550 serial port, with the machine's pass evidence on the same wire"

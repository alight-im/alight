#!/bin/sh
# Execute the debug network probe on QEMU's q35 machine (Tarwin section
# 28.5): the debug image's polled virtio-net driver, fixed TCP endpoint
# and production debugger byte pump carry a real remote-protocol session
# against the host debugger through QEMU's user networking. The host
# resolves the endpoint by ARP, completes the TCP handshake, reads and
# writes exact registers and memory both ways in hexadecimal and
# binary form, requires exact memory-search, memory-checksum and
# breakpoint-mutation evidence and exact thread-inventory, selection,
# halt-reason and per-thread register evidence and exact
# monitor-console and per-processor attribute evidence and exact chunked
# query-transfer, memory-map, region-info and JSON inventory
# evidence, is refused exactly
# out of range and detaches.
#
# X64_QEMU names the emulator to use; EMBEDDED_SWIFTC names the swift.org
# toolchain compiler when the `swiftc` on PATH cannot build freestanding
# Embedded Swift. Without QEMU or such a compiler the probe reports that it
# did not run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 debug network: NOT RUN, no $qemu"
  exit 0
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "x64 debug network: NOT RUN, no python3 for the host peer"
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
  -nodefaults -nographic -serial none -monitor none \
  -kernel "$out/network-probe.elf" \
  -netdev user,id=n0,hostfwd=tcp:127.0.0.1:$port-:2159 \
  -device virtio-net-pci,netdev=n0 \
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
  echo "x64 debug network: the host debugger did not see the exact session" >&2
  exit 1
fi
cat "$out/peer.log"

set +e
wait "$machine"
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 33 ]; then
  echo "qemu x64 debug network probe exited with status $status" >&2
  exit 1
fi
if ! grep -Fx 'X64-DEBUG-NETWORK' "$out/qemu.log" >/dev/null; then
  echo "x64 debug network: the probe did not pass on the machine" >&2
  exit 1
fi

echo "x64 debug network: ARP, the TCP handshake and an exact remote-protocol register and memory session with detach against the host debugger through QEMU's user networking"

#!/bin/sh
# Compile the kernel-profile part of TarwinNet (decision NET-036) as Embedded
# Swift with allocation disabled, for aarch64, x64 and rv64. Every file named
# here must compile without allocating, so a file once converted can never
# silently go back. The set grows as the rest of the module is converted;
# conformance/check-embedded.sh compiles the whole module.
#
#   check-kernel-profile.sh        (SWIFTC overrides swiftc found on PATH)
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
swiftc=${SWIFTC:-swiftc}
command -v "$swiftc" > /dev/null || { echo "check-kernel-profile: $swiftc not found on PATH" >&2; exit 2; }
files="NetBytes TimerQueue Sha256 Ipv4 Ipv6Chain Datagram Rss Pacing AccEcn BbrControl CubicControl PragueControl TcpSegment TcpReset TcpReceiveCoalescing TcpFastOpen IpHeader UdpOutput RawOutput Icmp IcmpGeneration TcpSegmentation WordMap MultipathTokens AcceptQueue LiaControl UdpOffload FlowTable TcpReceive IpReassembly Neighbors RssIngress PacketFilter Mptcp"
set --
for file in $files; do set -- "$@" "$here/Sources/TarwinNet/$file.swift"; done
# A parameter or property of array, dictionary or set type compiles without
# allocating yet still makes the caller allocate; a converted file has none.
status=0
for file in "$@"; do
  if grep -nE '\[[A-Z][A-Za-z0-9]*( *: *[A-Z][A-Za-z0-9]*)?\]|\b(Array|ArraySlice|ContiguousArray|Dictionary|Set)\b|\bclass\b' "$file" \
    | grep -vE '^[0-9]+: *//'; then
    echo "check-kernel-profile: $file uses a collection or class type" >&2
    status=1
  fi
done
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  echo "COMPILE $target:TarwinNet kernel profile"
  if ! nice -n 10 "$swiftc" -target "$target" -wmo -O -no-allocations -parse-as-library \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-experimental-feature Volatile \
    -enable-builtin-module -module-name TarwinNetProfile -c "$@" -o "$out/$target.o"; then
    status=1
  fi
done
exit $status

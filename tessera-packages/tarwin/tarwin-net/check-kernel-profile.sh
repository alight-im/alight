#!/bin/sh
# Compile the kernel-profile part of TarwinNet (decision NET-036) as Embedded
# Swift with allocation disabled, for aarch64, x64 and rv64. Every file named
# here must compile without allocating, so a file once converted can never
# silently go back. The set grows as the rest of the module is converted;
# conformance/check-embedded.sh compiles the whole module.
#
#   check-kernel-profile.sh        (SWIFTC overrides swiftc found on PATH;
#                                   TARGETS narrows the target triples)
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
swiftc=${SWIFTC:-swiftc}
command -v "$swiftc" > /dev/null || { echo "check-kernel-profile: $swiftc not found on PATH" >&2; exit 2; }
files="ClosingStreams ConnectionTable PumpDatagramChains PumpSignals TcpConnection TcpConnectionLayout TcpListener EndpointTable EndpointGrant EndpointShutdown EndpointVectors ApplicationPolicy UdpErrors EthernetInput RxCompletionRetries RxDriver TcpStates TxBridge TxPins TxPinReleaseTable NetBuffers Datagram DatagramScatterBatch Rss Pacing AccEcn BbrControl CubicControl PragueControl TcpSegment TcpReset TcpReceiveCoalescing TcpFastOpen IpHeader UdpOutput RawOutput RawInput RawEndpoint Icmp IcmpGeneration TcpSegmentation WordMap MultipathTokens AcceptQueue LiaControl UdpOffload TcpReceive RssIngress PacketFilter PacketFilterTable EndpointFilter EndpointFilterTable OperationTable Mptcp InterfaceTx MpHandshake RxRing NetEgressQueue NetInterface EndpointRingTable ApplicationPolicyTable GroupMembership MptcpData MpScheduler MpSession Receive MessageRing DatagramEgress Tunnel TcpOutput TcpFlights TcpPath InitialSequence MpMappings MpSubflowEvents TcpReferenceHolds TcpReferenceReleaseTable TcpOptionSpace TcpPeerSyn TcpHalfOpens TcpJoinResets NetRxLanes Pings UdpMailbox EthernetLink MpReadable MpSubflowStates MpPending MpFacts MpControl MpPipeLayout MpPipeReceiveHosted MpPipeSchedulerHosted MpPipe LoopbackQueue UdpFragmentation UdpSegmentation PumpConnectionTables PumpListenerChains PumpRawChains TcpListenerTable PumpTrafficMarks PumpSessionKeys PumpJoinTokens MpSubflowBindings PumpSessionObjects PumpObjectList ReferencedTransmitTable DirectWriteTable TunnelObjects"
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
  # Assertion messages are ordinary Strings whose construction machinery is
  # instantiated before dead-code elimination even when the trap itself is
  # unreachable. The profile therefore spells no string literal at all;
  # precondition still reports file and line when an owner invariant breaks.
  if grep -n '"' "$file" | grep -vE '^[0-9]+: *//'; then
    echo "check-kernel-profile: $file uses string machinery" >&2
    status=1
  fi
done
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
# The modules converted files import, in dependency order. Each is compiled
# under the same rules; a failure there is reported and fails the check.
modules="tarwin-syscall/Sources/TarwinABI tarwin-syscall/Sources/TarwinSyscall tarwin-object/Sources/TarwinObject tarwin-ipc/Sources/TarwinIPC tarwin-device/Sources/TarwinIoCompletion tarwin-net/Sources/TarwinNetWire tarwin-net/ipv6/Sources/TarwinNetIPv6"
for target in ${TARGETS:-aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi}; do
  dir="$out/$target"
  mkdir "$dir"
  compile() {
    nice -n 10 "$swiftc" -target "$target" -wmo -O -no-allocations -parse-as-library \
      -enable-experimental-feature Embedded -enable-experimental-feature Extern \
      -enable-experimental-feature RawLayout -enable-experimental-feature Volatile \
      -enable-builtin-module -I "$dir" "$@"
  }
  for path in $modules; do
    module=${path##*/}
    if ! compile -module-name "$module" -emit-module -emit-module-path "$dir/$module.swiftmodule" \
      -c "$here/../$path"/*.swift -o "$dir/$module.o"; then
      echo "check-kernel-profile: $target:$module does not compile" >&2
      status=1
    fi
  done
  echo "COMPILE $target:TarwinNet kernel profile"
  if ! compile -module-name TarwinNetProfile -c "$@" -o "$dir/profile.o"; then
    status=1
  fi
done
exit $status

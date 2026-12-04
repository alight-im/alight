#!/bin/sh
# Object-only Embedded Swift check for the guest presentation encoder and
# shared-memory transport. It does not link, boot or certify a kernel.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
compiler=${SWIFTC:-swiftc}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  "$compiler" -target "$target" -wmo -Osize -parse-as-library \
    -enable-experimental-feature Embedded -no-allocations \
    -module-name TvGpuEmbeddedCheck -emit-object \
    "$here/Sources/TvGpuGuest/MetalPresentation.swift" \
    "$here/Sources/TvGpuGuest/Profile.swift" \
    "$here/Sources/TvGpuGuest/Doorbell.swift" \
    "$here/Sources/TvGpuGuest/DoorbellStore.swift" \
    "$here/Sources/TvGpuGuest/Diagnostics.swift" \
    "$here/Sources/TvGpuGuest/Log.swift" \
    "$here/Sources/TvGpuGuest/Ring.swift" \
    "$here/Sources/TvGpuGuest/Transport.swift" \
    "$here/Sources/TvGpuGuest/Teardown.swift" \
    "$here/Sources/TvGpuGuest/PresentationChannel.swift" \
    "$here/Sources/TvGpuGuest/SoftwarePresentation.swift" \
    "$here/Sources/TvGpuGuest/SoftwareDevice.swift" \
    "$here/Sources/TvGpuGuest/DeviceService.swift" \
    "$here/Sources/TvGpuGuest/DeviceInterface.swift" \
    "$here/Sources/TvGpuGuest/LaneBinding.swift" \
    "$here/Sources/TvGpuGuest/PreSurfaceService.swift" \
    "$here/Sources/TvGpuGuest/MachineDevice.swift" \
    "$here/Sources/TvGpuGuest/ControlClient.swift" \
    "$here/Sources/TvGpuGuest/Output.swift" \
    "$here/Sources/TvGpuGuest/InputRouter.swift" \
    -o "$out/tvgpu-$target.o"
done
printf '%s\n' 'embedded objects: aarch64 x86_64 rv64'

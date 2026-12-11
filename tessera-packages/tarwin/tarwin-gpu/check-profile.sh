#!/bin/sh
# Object-only Embedded Swift check for tarwin-gpu. It does not link, boot or
# certify a kernel.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
compiler=${SWIFTC:-swiftc}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  for dep in \
    tarwin-object:TarwinObject \
    tarwin-syscall:TarwinABI \
    tarwin-syscall:TarwinSyscall \
    tarwin-time:TarwinTime \
    tarwin-sched:TarwinSched
  do
    name=${dep#*:}
    # RawLayout: tarwin-sched initializes its run queue in place.
    "$compiler" -I "$out" -target "$target" -enable-experimental-feature Embedded \
      -enable-experimental-feature RawLayout \
      -O -wmo -parse-as-library -emit-module -module-name "$name" \
      "$here/../${dep%:*}/Sources/$name"/*.swift \
      -emit-module-path "$out/$name.swiftmodule"
  done
  "$compiler" -I "$out" -target "$target" -enable-experimental-feature Embedded \
    -O -wmo -parse-as-library -emit-object -module-name TarwinGPU \
    "$here"/Sources/TarwinGPU/*.swift -o "$out/$target.o"
  "$compiler" -I "$out" -target "$target" -enable-experimental-feature Embedded \
    -O -wmo -parse-as-library -emit-object -no-allocations -module-name TarwinGPUCritical \
    "$here/Sources/TarwinGPU/Timeline.swift" \
    "$here/Sources/TarwinGPU/CompletionOrder.swift" \
    "$here/Sources/TarwinGPU/FenceObject.swift" \
    "$here/Sources/TarwinGPU/FenceCalls.swift" \
    "$here/Sources/TarwinGPU/DriverCalls.swift" \
    "$here/Sources/TarwinGPU/Presentation.swift" \
    "$here/Sources/TarwinGPU/Memory.swift" \
    "$here/Sources/TarwinGPU/MosaicDisplayTransport.swift" \
    "$here/Sources/TarwinGPU/AddressSpace.swift" \
    "$here/Sources/TarwinGPU/AddressReservation.swift" \
    "$here/Sources/TarwinGPU/DeviceMemory.swift" \
    "$here/Sources/TarwinGPU/Doorbell.swift" \
    "$here/Sources/TarwinGPU/Context.swift" \
    "$here/Sources/TarwinGPU/Resources.swift" \
    "$here/Sources/TarwinGPU/Sharing.swift" \
    "$here/Sources/TarwinGPU/UserQueue.swift" \
    "$here/Sources/TarwinGPU/MediatedQueue.swift" \
    "$here/Sources/TarwinGPU/Sparse.swift" \
    "$here/Sources/TarwinGPU/VideoSession.swift" \
    "$here/Sources/TarwinGPU/OutputProtection.swift" \
    "$here/Sources/TarwinGPU/Program.swift" \
    "$here/Sources/TarwinGPU/Accelerator.swift" \
    "$here/Sources/TarwinGPU/Recovery.swift" \
    "$here/Sources/TarwinGPU/Observability.swift" \
    "$here/Sources/TarwinGPU/SharedVirtual.swift" \
    -o "$out/$target-critical.o"
done
printf '%s\n' 'embedded objects: aarch64 x86_64 rv64'

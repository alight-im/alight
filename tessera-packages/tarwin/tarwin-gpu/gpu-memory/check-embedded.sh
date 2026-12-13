#!/bin/sh
# Compile TarwinGPUMemory, the memory manager and the kernel modules it joins as freestanding
# Embedded Swift with heap allocation disabled, for every Tarwin target. A
# change that type-checks on the host but cannot enter the kernel image fails
# here. It does not link or boot a kernel.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-swiftc}

# The third argument is empty for tarwin-gpu itself, whose host-side tables
# allocate; its kernel-critical files are checked without allocation by
# tarwin-gpu/check-profile.sh, and what this package uses of it is
# specialized, and so checked, in TarwinGPUKernel.
compile_module() {
    module=$1
    path=$2
    nice -n 10 "$compiler" \
        -target "$target" -wmo -O ${3--no-allocations} -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-experimental-feature Volatile \
        -enable-builtin-module \
        -I "$dir" -module-name "$module" \
        -emit-module -emit-module-path "$dir/$module.swiftmodule" \
        -c "$root/$path"/*.swift -o "$dir/$module.o"
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    dir="$out/$target"
    mkdir "$dir"
    compile_module TarwinABI tarwin-syscall/Sources/TarwinABI
    compile_module TarwinSyscall tarwin-syscall/Sources/TarwinSyscall
    compile_module KCore kcore/Sources/KCore
    compile_module TarwinTime tarwin-time/Sources/TarwinTime
    compile_module TarwinObject tarwin-object/Sources/TarwinObject
    compile_module TarwinSync tarwin-sync/Sources/TarwinSync
    compile_module TarwinSched tarwin-sched/Sources/TarwinSched
    compile_module TarwinWaitDonation tarwin-syscall/wait-donation/Sources/TarwinWaitDonation
    compile_module TarwinGPUDonation tarwin-gpu/gpu-donation/Sources/TarwinGPUDonation
    compile_module TarwinBoot tarwin-boot/Sources/TarwinBoot
    compile_module TarwinSecurity tarwin-security/Sources/TarwinSecurity
    compile_module TarwinLoader tarwin-loader/Sources/TarwinLoader
    compile_module TarwinRandomCore tarwin-security/random/Sources/TarwinRandomCore
    compile_module TarwinKernelRandom tarwin-security/random/Sources/TarwinKernelRandom
    compile_module TarwinIPC tarwin-ipc/Sources/TarwinIPC
    compile_module TarwinIoCompletion tarwin-device/Sources/TarwinIoCompletion
    compile_module TarwinDevice tarwin-device/Sources/TarwinDevice
    compile_module TarwinObjectCalls tarwin-syscall/providers/Sources/TarwinObjectCalls
    compile_module TarwinSyncCalls tarwin-syscall/providers/Sources/TarwinSyncCalls
    compile_module TarwinKernelCalls tarwin-syscall/providers/Sources/TarwinKernelCalls
    compile_module TarwinCallKernel tarwin-syscall/providers/Sources/TarwinCallKernel
    compile_module TarwinSecurityKernel tarwin-security/security-kernel/Sources/TarwinSecurityKernel
    compile_module TarwinDeviceKernel tarwin-device/kernel/Sources/TarwinDeviceKernel
    compile_module TarwinGPU tarwin-gpu/Sources/TarwinGPU ""
    compile_module TarwinGPUKernel tarwin-gpu/gpu-kernel/Sources/TarwinGPUKernel
    compile_module TarwinMM tarwin-mm/Sources/TarwinMM
    compile_module TarwinMMVirt tarwin-mm/virt/Sources/TarwinMMVirt
    compile_module TarwinMMReclaim tarwin-mm/reclaim/Sources/TarwinMMReclaim
    compile_module TarwinMMVirtReclaim tarwin-mm/virt/Sources/TarwinMMVirtReclaim
    compile_module TarwinMMCalls tarwin-mm/calls/Sources/TarwinMMCalls
    compile_module TarwinMemoryKernel tarwin-mm/memory-kernel/Sources/TarwinMemoryKernel
    compile_module TarwinGPUMemory tarwin-gpu/gpu-memory/Sources/TarwinGPUMemory
    compile_module TarwinGPUMemoryKernel tarwin-gpu/gpu-memory/Sources/TarwinGPUMemoryKernel
    compile_module TarwinGPUMemoryKernelProbe tarwin-gpu/gpu-memory/EmbeddedKernel
    # Specialize the machine-composition witnesses with one concrete machine;
    # generic module typechecking alone does not prove their embedded code.
    compile_module TarwinGPUMemoryProbe tarwin-gpu/gpu-memory/Embedded
    echo "Compiled TarwinGPUMemory and TarwinGPUMemoryKernel: $target"
done

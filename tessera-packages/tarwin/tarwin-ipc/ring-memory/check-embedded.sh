#!/bin/sh
# Compile TarwinIPCMemory, the memory manager and the kernel modules it joins as freestanding
# Embedded Swift with heap allocation disabled, for every Tarwin target. A
# change that type-checks on the host but cannot enter the kernel image fails
# here. It does not link or boot a kernel.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../swiftq.sh"
compiler=${SWIFTC:-swiftc}

compile_module() {
    module=$1
    path=$2
    tarwin_ipc_swiftq "$compiler" \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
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
    compile_module TarwinSecurity tarwin-security/Sources/TarwinSecurity
    compile_module TarwinSecurityKernel tarwin-security/security-kernel/Sources/TarwinSecurityKernel
    compile_module TarwinTime tarwin-time/Sources/TarwinTime
    compile_module TarwinTimeDeep tarwin-time/deep/Sources/TarwinTimeDeep
    compile_module TarwinObject tarwin-object/Sources/TarwinObject
    compile_module TarwinSync tarwin-sync/Sources/TarwinSync
    compile_module TarwinSched tarwin-sched/Sources/TarwinSched
    compile_module TarwinSchedEnergy tarwin-sched/energy/Sources/TarwinSchedEnergy
    compile_module TarwinSchedKernel tarwin-sched/sched-kernel/Sources/TarwinSchedKernel
    compile_module TarwinIPC tarwin-ipc/Sources/TarwinIPC
    compile_module TarwinIPCChannels tarwin-ipc/Sources/TarwinIPCChannels
    compile_module TarwinIPCObservers tarwin-ipc/Sources/TarwinIPCObservers
    compile_module TarwinObjectCalls tarwin-syscall/providers/Sources/TarwinObjectCalls
    compile_module TarwinSyncCalls tarwin-syscall/providers/Sources/TarwinSyncCalls
    compile_module TarwinKernelCalls tarwin-syscall/providers/Sources/TarwinKernelCalls
    compile_module TarwinCallKernel tarwin-syscall/providers/Sources/TarwinCallKernel
    compile_module TarwinChannelCalls tarwin-syscall/channel-calls/Sources/TarwinChannelCalls
    compile_module TarwinIPCServices tarwin-ipc/services/Sources/TarwinIPCServices
    compile_module TarwinIPCKernel tarwin-ipc/kernel/Sources/TarwinIPCKernel
    compile_module TarwinMM tarwin-mm/Sources/TarwinMM
    compile_module TarwinMMVirt tarwin-mm/virt/Sources/TarwinMMVirt
    compile_module TarwinMMReclaim tarwin-mm/reclaim/Sources/TarwinMMReclaim
    compile_module TarwinMMVirtReclaim tarwin-mm/virt/Sources/TarwinMMVirtReclaim
    compile_module TarwinMMCalls tarwin-mm/calls/Sources/TarwinMMCalls
    compile_module TarwinMemoryKernel tarwin-mm/memory-kernel/Sources/TarwinMemoryKernel
    compile_module TarwinIPCMemory tarwin-ipc/ring-memory/Sources/TarwinIPCMemory
    echo "Compiled TarwinIPCMemory: $target"
done

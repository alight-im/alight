#!/bin/sh
# Compile TarwinPowerKernel and the kernel modules it joins as freestanding
# Embedded Swift with heap allocation disabled, for every Tarwin target. A
# change that type-checks on the host but cannot enter the kernel image fails
# here. It does not link or boot a kernel.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../swiftq.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-swiftc}

compile_module() {
    module=$1
    path=$2
    tarwin_power_swiftq "$compiler" \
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
    compile_module TarwinTime tarwin-time/Sources/TarwinTime
    compile_module TarwinTimeDeep tarwin-time/deep/Sources/TarwinTimeDeep
    compile_module TarwinObject tarwin-object/Sources/TarwinObject
    compile_module TarwinSync tarwin-sync/Sources/TarwinSync
    compile_module TarwinSched tarwin-sched/Sources/TarwinSched
    compile_module TarwinBoot tarwin-boot/Sources/TarwinBoot
    compile_module TarwinIPC tarwin-ipc/Sources/TarwinIPC
    compile_module TarwinIPCChannels tarwin-ipc/Sources/TarwinIPCChannels
    compile_module TarwinIPCObservers tarwin-ipc/Sources/TarwinIPCObservers
    compile_module TarwinIoCompletion tarwin-device/Sources/TarwinIoCompletion
    compile_module TarwinObjectCalls tarwin-syscall/providers/Sources/TarwinObjectCalls
    compile_module TarwinSyncCalls tarwin-syscall/providers/Sources/TarwinSyncCalls
    compile_module TarwinKernelCalls tarwin-syscall/providers/Sources/TarwinKernelCalls
    compile_module TarwinCallKernel tarwin-syscall/providers/Sources/TarwinCallKernel
    compile_module TarwinPower tarwin-power/Sources/TarwinPower
    compile_module TarwinPowerPolicy tarwin-power/Sources/TarwinPowerPolicy
    compile_module TarwinThermal tarwin-power/thermal/Sources/TarwinThermal
    compile_module TarwinPowerKernel tarwin-power/power-kernel/Sources/TarwinPowerKernel
    echo "Compiled TarwinPowerKernel: $target"
done

#!/bin/sh
# Compile TarwinBlockKernel, the QoS kernel and lifecycle integration, and the
# kernel modules they join as freestanding Embedded Swift with heap allocation
# disabled, for every Tarwin target. A change that type-checks on the host but
# cannot enter the kernel image fails here. It does not link or boot a kernel.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
compiler=${SWIFTC:-swiftc}
queue=${TARWIN_SWIFTQ:-$(command -v swiftq 2>/dev/null || true)}
if [ -z "$queue" ]; then
    echo "swiftq is required for Swift compile invocations" >&2
    exit 2
fi

compile_module() {
    module=$1
    path=$2
    shift 2
    "$queue" run "$compiler" \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-experimental-feature Volatile \
        "$@" \
        -enable-builtin-module \
        -I "$dir" -module-name "$module" \
        -emit-module -emit-module-path "$dir/$module.swiftmodule" \
        -c "$root/$path"/*.swift -o "$dir/$module.o" 2>"$dir/$module.log" \
        || { cat "$dir/$module.log" >&2; exit 1; }
}

for target in ${TARGETS:-aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi}; do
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
    compile_module TarwinSchedKernel tarwin-sched/sched-kernel/Sources/TarwinSchedKernel
    compile_module TarwinBoot tarwin-boot/Sources/TarwinBoot
    compile_module TarwinIPC tarwin-ipc/Sources/TarwinIPC
    compile_module TarwinIPCChannels tarwin-ipc/Sources/TarwinIPCChannels
    compile_module TarwinIPCObservers tarwin-ipc/Sources/TarwinIPCObservers
    compile_module TarwinIoCompletion tarwin-device/Sources/TarwinIoCompletion
    compile_module TarwinDevice tarwin-device/Sources/TarwinDevice \
        -enable-experimental-feature SuppressedAssociatedTypes
    compile_module TarwinObjectCalls tarwin-syscall/providers/Sources/TarwinObjectCalls
    compile_module TarwinSyncCalls tarwin-syscall/providers/Sources/TarwinSyncCalls
    compile_module TarwinKernelCalls tarwin-syscall/providers/Sources/TarwinKernelCalls
    compile_module TarwinCallKernel tarwin-syscall/providers/Sources/TarwinCallKernel
    compile_module TarwinChannelCalls tarwin-syscall/channel-calls/Sources/TarwinChannelCalls
    compile_module TarwinIPCKernel tarwin-ipc/kernel/Sources/TarwinIPCKernel
    compile_module TarwinMM tarwin-mm/Sources/TarwinMM
    compile_module TarwinMMVirt tarwin-mm/virt/Sources/TarwinMMVirt
    compile_module TarwinMMReclaim tarwin-mm/reclaim/Sources/TarwinMMReclaim
    compile_module TarwinMMCalls tarwin-mm/calls/Sources/TarwinMMCalls
    compile_module TarwinMemoryKernel tarwin-mm/memory-kernel/Sources/TarwinMemoryKernel
    compile_module TarwinLaunchKernel tarwin-syscall/launch/Sources/TarwinLaunchKernel
    compile_module TarwinTaskLifecycle tarwin-task/lifecycle/Sources/TarwinTaskLifecycle
    compile_module TarwinBlockWire tarwin-block/Sources/TarwinBlockWire
    compile_module TarwinBlockDriver tarwin-block/Sources/TarwinBlockDriver \
        -enable-experimental-feature SuppressedAssociatedTypes
    compile_module TarwinBlock tarwin-block/Sources/TarwinBlock
    compile_module TarwinBlockQos tarwin-block/qos/Sources/TarwinBlockQos
    compile_module TarwinBlockQosKernel tarwin-block/qos/kernel/Sources/TarwinBlockQosKernel
    compile_module TarwinBlockQosLifecycle tarwin-block/qos/lifecycle-consumer/Sources/TarwinBlockQosLifecycle
    compile_module TarwinBlockKernel tarwin-block/kernel-ports/Sources/TarwinBlockKernel
    echo "Compiled TarwinBlockDriver, TarwinBlockKernel, TarwinBlockQosKernel and TarwinBlockQosLifecycle: $target"
done

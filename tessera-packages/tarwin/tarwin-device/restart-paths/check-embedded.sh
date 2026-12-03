#!/bin/sh
# Compile TarwinDeviceRestartPaths and what it joins (the restart table of
# tarwin-device/kernel, TarwinBlock, and the kernel-profile files of
# TarwinNet that tarwin-net/check-kernel-profile.sh names) as freestanding
# Embedded Swift with heap allocation disabled, for every Tarwin target. A
# change that type-checks on the host but cannot enter the kernel image
# fails here. It does not link or boot a kernel.
#
#   check-embedded.sh        (SWIFTC overrides swiftc found on PATH;
#                             TARGETS narrows the target triples)
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-swiftc}

# The files of TarwinNet that compile without allocating: that package's own
# check owns the list.
files=$(sed -n 's/^files="\(.*\)"$/\1/p' "$root/tarwin-net/check-kernel-profile.sh")
[ -n "$files" ] || { echo "check-embedded: no kernel-profile file list in tarwin-net" >&2; exit 2; }
net=
for file in $files; do net="$net $root/tarwin-net/Sources/TarwinNet/$file.swift"; done

compile() {
    module=$1
    shift
    nice -n 10 "$compiler" \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-experimental-feature Volatile \
        -enable-builtin-module \
        -I "$dir" -module-name "$module" \
        -emit-module -emit-module-path "$dir/$module.swiftmodule" \
        -c "$@" -o "$dir/$module.o"
}
compile_module() { compile "$1" "$root/$2"/*.swift; }

for target in ${TARGETS:-aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi}; do
    dir="$out/$target"
    mkdir "$dir"
    compile_module TarwinABI tarwin-syscall/Sources/TarwinABI
    compile_module TarwinSyscall tarwin-syscall/Sources/TarwinSyscall
    compile_module KCore kcore/Sources/KCore
    compile_module TarwinTime tarwin-time/Sources/TarwinTime
    compile_module TarwinObject tarwin-object/Sources/TarwinObject
    compile_module TarwinSync tarwin-sync/Sources/TarwinSync
    compile_module TarwinSched tarwin-sched/Sources/TarwinSched
    compile_module TarwinBoot tarwin-boot/Sources/TarwinBoot
    compile_module TarwinIPC tarwin-ipc/Sources/TarwinIPC
    compile_module TarwinIoCompletion tarwin-device/Sources/TarwinIoCompletion
    compile_module TarwinDevice tarwin-device/Sources/TarwinDevice
    compile_module TarwinObjectCalls tarwin-syscall/providers/Sources/TarwinObjectCalls
    compile_module TarwinSyncCalls tarwin-syscall/providers/Sources/TarwinSyncCalls
    compile_module TarwinKernelCalls tarwin-syscall/providers/Sources/TarwinKernelCalls
    compile_module TarwinCallKernel tarwin-syscall/providers/Sources/TarwinCallKernel
    compile_module TarwinDeviceKernel tarwin-device/kernel/Sources/TarwinDeviceKernel
    compile_module TarwinBlockWire tarwin-block/Sources/TarwinBlockWire
    compile_module TarwinBlock tarwin-block/Sources/TarwinBlock
    compile_module TarwinNetWire tarwin-net/Sources/TarwinNetWire
    # shellcheck disable=SC2086
    compile TarwinNet $net
    compile_module TarwinDeviceRestartPaths \
        tarwin-device/restart-paths/Sources/TarwinDeviceRestartPaths
    echo "Compiled TarwinDeviceRestartPaths: $target"
done

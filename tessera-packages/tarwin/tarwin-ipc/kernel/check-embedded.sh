#!/bin/sh
# Compile TarwinIPCKernel and the kernel modules it joins as freestanding
# Embedded Swift with heap allocation disabled, for every Tarwin target. A
# change that type-checks on the host but cannot enter the kernel image fails
# here. It does not link or boot a kernel.
#
# Tarwin section 8.1: TarwinIPCKernel itself is additionally held to the
# kernel profile, the way tarwin-syscall's and tarwin-ipc's portable modules
# are by their own scripts: TARWIN-K0001 context discipline, TARWIN-K0003
# unsafe invariants, the floating-point rule and the recursion bound, checked
# by tarwin-kernel-check over the module's strict-memory-safety SIL for each
# target, with unmarked unsafe constructs, unwind tables and floating-point
# or vector registers in the aarch64 object refused. The modules it joins
# are compiled here as interfaces and objects only; their own packages'
# scripts hold them to the profile.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../swiftq.sh"
compiler=${SWIFTC:-swiftc}

if [ -n "${TARWIN_KERNEL_CHECK_TOOL:-}" ]; then
    tool=$TARWIN_KERNEL_CHECK_TOOL
else
    scratch=${TARWIN_KERNEL_CHECK_SCRATCH:-$out/build}
    tarwin_ipc_swiftq swift build -j 2 --package-path "$root/kcore" \
        --scratch-path "$scratch" --product tarwin-kernel-check \
        >"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
    tool=$(swift build --package-path "$root/kcore" --scratch-path "$scratch" \
        --show-bin-path)/tarwin-kernel-check
fi

compile_module() {
    module=$1
    path=$2
    tarwin_ipc_swiftq "$compiler" \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -I "$dir" -module-name "$module" \
        -emit-module -emit-module-path "$dir/$module.swiftmodule" \
        -c "$root/$path"/*.swift -o "$dir/$module.o"
}

# The kernel profile over one module of this package: strict-memory-safety
# SIL for tarwin-kernel-check, then the machine-code rules on an object
# compiled the way the kernel compiles it.
profile_module() {
    module=$1
    path=$2
    tarwin_ipc_swiftq "$compiler" \
        -target "$target" -wmo -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -I "$dir" -module-name "$module" -strict-memory-safety \
        -emit-silgen -Xllvm -sil-print-debuginfo \
        -o "$dir/$module.sil" "$root/$path"/*.swift \
        2>"$dir/$module.sil.log" || { cat "$dir/$module.sil.log" >&2; exit 1; }
    # Strict memory safety makes the compiler demand `unsafe` on every unsafe
    # construct, so a warning here is an unmarked one TARWIN-K0003 could not
    # see.
    if grep -F 'StrictMemorySafety' "$dir/$module.sil.log" >/dev/null; then
        cat "$dir/$module.sil.log" >&2
        echo "$module ($target) has unsafe constructs not marked \`unsafe\`" >&2
        exit 1
    fi
    set --
    for file in "$root/$path"/*.swift; do set -- "$@" --source "$file"; done
    "$tool" --module "$module" --sil "$dir/$module.sil" "$@"

    # Rules 2 and 4 on the machine code, compiled the way a kernel object is.
    case $target in
        aarch64-*) set_regs="-Xcc -mgeneral-regs-only" ;;
        *) set_regs= ;;
    esac
    # shellcheck disable=SC2086
    tarwin_ipc_swiftq "$compiler" \
        -target "$target" -wmo -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -I "$dir" -module-name "$module" \
        -Osize -no-allocations $set_regs -Xfrontend -disable-stack-protector \
        -c "$root/$path"/*.swift -o "$dir/$module.profile.o" \
        2>"$dir/$module.object.log" || { cat "$dir/$module.object.log" >&2; exit 1; }
    if llvm-objdump -h "$dir/$module.profile.o" | grep -E '\.eh_frame|\.gcc_except_table' >/dev/null; then
        echo "$module ($target) was built with unwind tables" >&2
        exit 1
    fi
    case $target in
        aarch64-*)
            llvm-objdump -d --no-show-raw-insn "$dir/$module.profile.o" \
                | awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' | sed 's/<[^>]*>//g' \
                | grep -E '(^|[[:space:],[{(])[vqdshbz][0-9]+([] ,.})]|$)' >"$dir/$module.fp" || true
            if [ -s "$dir/$module.fp" ]; then
                head -n 20 "$dir/$module.fp" >&2
                echo "$module ($target) uses floating-point or vector registers" >&2
                exit 1
            fi ;;
    esac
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
    compile_module TarwinSchedEnergy tarwin-sched/energy/Sources/TarwinSchedEnergy
    compile_module TarwinSchedKernel tarwin-sched/sched-kernel/Sources/TarwinSchedKernel
    compile_module TarwinSyscallExact tarwin-syscall/edge/Sources/TarwinSyscallExact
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
    profile_module TarwinIPCKernel tarwin-ipc/kernel/Sources/TarwinIPCKernel
    echo "Compiled TarwinIPCKernel, kernel profile holds: $target"
done

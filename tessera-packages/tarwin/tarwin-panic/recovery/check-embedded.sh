#!/bin/sh
# Compile TarwinPanicRecovery and every kernel module it joins (TarwinPanic,
# TarwinBoot, TarwinTrace, TarwinUpdate, TRFS and what those import) as
# freestanding Embedded Swift with heap allocation disabled, for every Tarwin
# target. The recovery kernel is a kernel: a change that type-checks on the
# host but allocates, or needs a runtime the kernel does not have, fails
# here. `RecoveryProgram` is then composed over a device's parts
# (`EmbeddedComposition`), compiled the same way and linked with
# unreferenced sections dropped; the only symbols that may stay undefined are
# the device's parts, the freestanding C memory routines and the stack
# protector's, which the kernel supplies. It does not build or boot a
# recovery kernel. The host
# library and tools of this package are hosted Swift and are not compiled
# here (decision PN-054).
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tarwin=$(CDPATH= cd -- "$here/../.." && pwd)
compiler=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
tools=$(dirname -- "$compiler")
nm=${NM:-$tools/llvm-nm}
linker=${LD:-$tools/ld.lld}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

# The two sources `tarwin-update`'s build plugins add to `TarwinUpdate`,
# written by the same tools the plugins run.
update=$tarwin/tarwin-update
scratch=${TARWIN_UPDATE_SCRATCH:-$out/update-build}
generate() { # tool, input, output
    nice -n 10 swift run -j 2 --package-path "$update" --scratch-path "$scratch" "$1" "$2" "$3" \
        >"$out/$1.log" 2>&1 || { cat "$out/$1.log" >&2; exit 1; }
}
generate tarwin-call-table-digest \
    "$tarwin/tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift" "$out/RunningCallTable.swift"
generate tarwin-train-window "$tarwin/TARWIN-CHANGES.md" "$out/RunningTrainWindow.swift"

compile_module() { # module, source directory under the kernel packages, further arguments...
    module=$1
    path=$2
    shift 2
    nice -n 10 "$compiler" \
        -target "$target" -wmo -Osize -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-experimental-feature Volatile \
        -enable-builtin-module -Xfrontend -function-sections \
        -I "$dir" -module-name "$module" \
        -emit-module -emit-module-path "$dir/$module.swiftmodule" \
        -c "$tarwin/$path"/*.swift "$@" -o "$dir/$module.o"
    objects="$objects $dir/$module.o"
}

for target in ${TARGETS:-aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi}; do
    dir=$out/$target
    mkdir "$dir"
    objects=
    compile_module TarwinABI tarwin-syscall/Sources/TarwinABI
    compile_module TarwinSyscall tarwin-syscall/Sources/TarwinSyscall
    compile_module KCore kcore/Sources/KCore
    compile_module TarwinTime tarwin-time/Sources/TarwinTime
    compile_module TarwinObject tarwin-object/Sources/TarwinObject
    compile_module TarwinSync tarwin-sync/Sources/TarwinSync
    compile_module TarwinSched tarwin-sched/Sources/TarwinSched
    compile_module TarwinIPC tarwin-ipc/Sources/TarwinIPC
    compile_module TarwinIoCompletion tarwin-device/Sources/TarwinIoCompletion
    compile_module TarwinMM tarwin-mm/Sources/TarwinMM
    compile_module TarwinFsWire trfs/Sources/TarwinFsWire
    compile_module TRFS trfs/Sources/TRFS
    compile_module TarwinBoot tarwin-boot/Sources/TarwinBoot
    compile_module TarwinTrace tarwin-trace/Sources/TarwinTrace
    compile_module TarwinUpdateDigest tarwin-update/Sources/TarwinUpdateDigest \
        -package-name tarwin_update
    compile_module TarwinUpdateVersion tarwin-update/Sources/TarwinUpdateVersion \
        -package-name tarwin_update
    compile_module TarwinUpdate tarwin-update/Sources/TarwinUpdate \
        -package-name tarwin_update "$out/RunningCallTable.swift" "$out/RunningTrainWindow.swift"
    compile_module TarwinPanic tarwin-panic/Sources/TarwinPanic
    compile_module TarwinPanicRecovery tarwin-panic/recovery/Sources/TarwinPanicRecovery
    echo "$target: TarwinPanicRecovery and the modules it joins compile in no-allocation Embedded Swift"

    # The program itself. It and the operations under it are generic, so
    # the module's object holds none of their code: Embedded Swift emits a
    # generic function where it is used with concrete types. The composition
    # in `EmbeddedComposition` is that use, with what only a device has
    # left as the C symbols `recovery_gate_device_*`.
    nice -n 10 "$compiler" \
        -target "$target" -wmo -Osize -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -Xfrontend -function-sections \
        -I "$dir" -module-name RecoveryGate \
        -c "$here/EmbeddedComposition"/*.swift -o "$dir/RecoveryGate.o"
    echo "$target: RecoveryProgram composed over a device's parts compiles in no-allocation Embedded Swift"

    # Linked the way a kernel links, keeping the composed program and every
    # function the recovery module itself declares: what stays undefined is
    # what a recovery kernel must supply. Two kinds of code in the module's
    # object are not roots. The copies of standard-library functions the
    # compiler emitted into it are kept only if the module's code reaches
    # them. And the `hashValue` and `hash(into:)` the compiler writes for
    # every enum without payloads, asked for or not, would bring in the
    # hasher's random seed (`arc4random_buf`), which no kernel has: if the
    # module's code hashed anything, that code would be a root and the symbol
    # would still be reported.
    "$nm" --defined-only "$dir/TarwinPanicRecovery.o" | awk '
        ($2 == "T" || $2 == "W") && $3 ~ /^\$e19TarwinPanicRecovery/ &&
        $3 !~ /9hashValueSivg$/ && $3 !~ /4hash4intoys6HasherVz_tF$/ {
            print "--undefined=" $3 }' >"$dir/roots"
    [ -s "$dir/roots" ] || {
        echo "$target: TarwinPanicRecovery's object defines no code" >&2; exit 1; }
    # shellcheck disable=SC2086
    "$linker" --gc-sections -e recovery_gate_serve "@$dir/roots" --error-limit=0 \
        "$dir/RecoveryGate.o" $objects -o "$dir/recovery.elf" 2>"$dir/link.log" || true
    sed -n 's/.*undefined symbol: //p' "$dir/link.log" | sort -u >"$dir/undefined"
    grep -Ev '^(recovery_gate_device_[a-z_]+|mem(set|cpy|move|cmp)|__stack_chk_(fail|guard))$' \
        "$dir/undefined" >"$dir/stray" || true
    if [ -s "$dir/stray" ]; then
        cat "$dir/stray" >&2
        echo "$target: the recovery program needs symbols a kernel does not supply" >&2
        exit 1
    fi
    if grep -v 'undefined symbol: \|^>>> \|^$\|too many errors' "$dir/link.log" | grep -q 'error:'; then
        cat "$dir/link.log" >&2
        echo "$target: the recovery program did not link" >&2
        exit 1
    fi
    # The link reached the device: a program whose code the linker dropped
    # would ask for none of its parts.
    for part in media_read media_write boot_set_read boot_set_write slot_state_write \
        manifest_authentic boot_set_claims check_credential discard_user_data memory_read \
        link_receive link_send
    do
        grep -Fxq "recovery_gate_device_$part" "$dir/undefined" || {
            echo "$target: the linked program never uses the device's $part" >&2; exit 1; }
    done
    echo "$target: linked; only the device's parts, the kernel's C memory routines and its stack protector are left to supply"
done

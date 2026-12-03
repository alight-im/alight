# Sourced by `check-embedded.sh` and `LiveRecoveryProbe/build.sh`: compiles
# TarwinPanicRecovery and every kernel module it joins as freestanding
# Embedded Swift with heap allocation disabled. The caller sets `tarwin` (the
# kernel packages' directory), `compiler` and `out` (a scratch directory),
# sources this file, then for each target sets `target` and `dir` and calls
# `compile_recovery_modules`, which leaves the objects' paths in `objects`.
# `EMBEDDED_SWIFTFLAGS` adds arguments to every compile.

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
    # shellcheck disable=SC2086
    nice -n 10 "$compiler" \
        -target "$target" -wmo -Osize -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-experimental-feature Volatile \
        -enable-builtin-module -Xfrontend -function-sections \
        ${EMBEDDED_SWIFTFLAGS:-} \
        -I "$dir" -module-name "$module" \
        -emit-module -emit-module-path "$dir/$module.swiftmodule" \
        -c "$tarwin/$path"/*.swift "$@" -o "$dir/$module.o"
    objects="$objects $dir/$module.o"
}

compile_recovery_modules() {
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
}

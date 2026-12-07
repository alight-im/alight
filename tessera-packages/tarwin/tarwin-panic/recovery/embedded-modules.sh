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
generated_dir=${TARWIN_UPDATE_GENERATED:-$out}
mkdir -p "$generated_dir"
generate() { # tool, input, output
    # Write beside the result and move it only when the text changed, so a
    # cached compile that reads it is not invalidated by an identical file.
    nice -n 10 swift run -j 2 --package-path "$update" --scratch-path "$scratch" "$1" "$2" "$3.new" \
        >"$out/$1.log" 2>&1 || { cat "$out/$1.log" >&2; exit 1; }
    if [ -f "$3" ] && cmp -s "$3.new" "$3"; then
        rm "$3.new"
    else
        mv "$3.new" "$3"
    fi
}
generate tarwin-call-table-digest \
    "$tarwin/tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift" "$generated_dir/RunningCallTable.swift"
generate tarwin-train-window "$tarwin/TARWIN-CHANGES.md" "$generated_dir/RunningTrainWindow.swift"

compile_module() { # module, source directory under the kernel packages, further arguments...
    module=$1
    path=$2
    shift 2
    strict=
    case $module in
        TarwinPanic|TarwinPanicRecovery) strict="-strict-memory-safety -warnings-as-errors" ;;
    esac
    # shellcheck disable=SC2086
    nice -n 10 "$compiler" \
        -target "$target" -wmo -Osize -no-allocations -parse-as-library \
        $strict \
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

# The modules in dependency order, as `module path` lines. The path is under
# the kernel packages directory. `check-kernel-profile.sh` lowers the same
# list, so the embedded compile and the profile check can never drift apart.
recovery_modules() {
    cat <<'EOF'
TarwinABI tarwin-syscall/Sources/TarwinABI
TarwinSyscall tarwin-syscall/Sources/TarwinSyscall
KCore kcore/Sources/KCore
TarwinTime tarwin-time/Sources/TarwinTime
TarwinObject tarwin-object/Sources/TarwinObject
TarwinSync tarwin-sync/Sources/TarwinSync
TarwinSched tarwin-sched/Sources/TarwinSched
TarwinIPC tarwin-ipc/Sources/TarwinIPC
TarwinIoCompletion tarwin-device/Sources/TarwinIoCompletion
TarwinMM tarwin-mm/Sources/TarwinMM
TarwinFsWire trfs/Sources/TarwinFsWire
TRFS trfs/Sources/TRFS
TarwinBoot tarwin-boot/Sources/TarwinBoot
TarwinSecurity tarwin-security/Sources/TarwinSecurity
TarwinAttest tarwin-security/attest/Sources/TarwinAttest
TarwinDebugImage tarwin-trace/debug-image/Sources/TarwinDebugImage
TarwinTrace tarwin-trace/Sources/TarwinTrace
TarwinUpdateDigest tarwin-update/Sources/TarwinUpdateDigest
TarwinUpdateVersion tarwin-update/Sources/TarwinUpdateVersion
TarwinUpdate tarwin-update/Sources/TarwinUpdate
TarwinPanic tarwin-panic/Sources/TarwinPanic
TarwinPanicRecovery tarwin-panic/recovery/Sources/TarwinPanicRecovery
EOF
}

compile_recovery_modules() {
    objects=
    # No pipeline around the loop: `objects` has to be set in this shell.
    while read -r module path; do
        package=
        generated=
        case $module in
            TarwinUpdateDigest|TarwinUpdateVersion|TarwinUpdate) package=tarwin_update ;;
        esac
        [ "$module" != TarwinUpdate ] || generated="$generated_dir/RunningCallTable.swift $generated_dir/RunningTrainWindow.swift"
        # shellcheck disable=SC2086
        compile_module "$module" "$path" ${package:+-package-name $package} $generated
    done <<EOF_MODULES
$(recovery_modules)
EOF_MODULES
}

#!/bin/sh
# Tarwin section 8.1: hold the recovery kernel's modules, together as the
# program links them, to the kernel profile. `tarwin-kernel-check` reads one
# SIL lowering of every module, so TARWIN-K0001 context discipline is checked
# across module boundaries; it also checks the floating-point rule, recursion
# bounds and every written `unsafe` invariant (TARWIN-K0003). TarwinPanic,
# TarwinPanicRecovery and the composition are lowered with strict memory
# safety and warnings as errors. The composition
# in `EmbeddedComposition` is part of the program: the recovery operations are
# generic, and their checked code is emitted at that use.
#
# Each module is lowered once, with its swiftmodule emitted in the same
# compiler invocation for the modules that import it. TARGETS overrides the
# three kernel targets for a quicker local run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tarwin=$(CDPATH= cd -- "$here/../.." && pwd)
packages=$(CDPATH= cd -- "$tarwin/.." && pwd)
kcore=$(CDPATH= cd -- "$tarwin/kcore" && pwd)
compiler=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

if [ -n "${TARWIN_KERNEL_CHECK_TOOL:-}" ]; then
    tool=$TARWIN_KERNEL_CHECK_TOOL
else
    scratch=${TARWIN_KERNEL_CHECK_SCRATCH:-$here/.build/kernel-profile-checker}
    nice -n 10 swift build -j 2 --package-path "$kcore" --scratch-path "$scratch" \
        --product tarwin-kernel-check >"$out/checker-build.log" 2>&1 ||
        { cat "$out/checker-build.log" >&2; exit 1; }
    tool=$(swift build --package-path "$kcore" --scratch-path "$scratch" --show-bin-path)/tarwin-kernel-check
fi

# The train-window and call-table generators are Swift package tools. Their
# build is independent of the target scratch, so keep it across runs.
TARWIN_UPDATE_SCRATCH=${TARWIN_UPDATE_SCRATCH:-$here/.build/update-tools}
TARWIN_UPDATE_GENERATED=${TARWIN_UPDATE_GENERATED:-$here/.build/update-generated}
export TARWIN_UPDATE_SCRATCH TARWIN_UPDATE_GENERATED
. "$here/embedded-modules.sh"

cache=${TARWIN_RECOVERY_PROFILE_CACHE:-$here/.build/kernel-profile}

emit_sil() { # module, source directory under the kernel packages, extra sources...
    module=$1
    path=$2
    shift 2
    strict=
    case $module in
        TarwinPanic|TarwinPanicRecord|TarwinPanicRecovery) strict="-strict-memory-safety -warnings-as-errors" ;;
    esac
    # shellcheck disable=SC2086
    nice -n 10 "$compiler" \
        -target "$target" -wmo -parse-as-library \
        $strict \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-experimental-feature Volatile \
        -enable-builtin-module \
        -I "$dir" -module-name "$module" \
        -emit-silgen -Xllvm -sil-print-debuginfo \
        -emit-module -emit-module-path "$dir/$module.swiftmodule.new" \
        "$tarwin/$path"/*.swift "$@" -o "$dir/$module.sil.new" \
        >"$dir/$module.sil.log" 2>&1 || {
            cat "$dir/$module.sil.log" >&2
            echo "$target: $module could not be lowered for the kernel-profile check" >&2
            rm -f "$dir/$module.sil.new" "$dir/$module.swiftmodule.new"
            exit 1
        }
    mv "$dir/$module.sil.new" "$dir/$module.sil"
    mv "$dir/$module.swiftmodule.new" "$dir/$module.swiftmodule"
}

for target in ${TARGETS:-aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi}; do
    # SIL and swiftmodule artifacts are cached under the package's ignored
    # build directory. A module is lowered again when one of its sources (or
    # the module before it) changed; the dependency order makes that exactly
    # the modules whose interfaces can differ.
    dir=$cache/$target
    mkdir -p "$dir"
    stale=
    arguments=$dir/kernel-profile.arguments
    : >"$arguments"
    # The same module list as the embedded compile. TarwinUpdate's generated
    # sources are part of its module here exactly as they are in the object.
    while read -r module path; do
        package=
        generated=
        case $module in
            TarwinUpdateDigest|TarwinUpdateVersion|TarwinUpdate) package=tarwin_update ;;
        esac
        [ "$module" != TarwinUpdate ] || generated="$TARWIN_UPDATE_GENERATED/RunningCallTable.swift $TARWIN_UPDATE_GENERATED/RunningTrainWindow.swift"
        sil=$dir/$module.sil
        if [ -z "$stale" ] && [ -f "$sil" ] && [ -f "$dir/$module.swiftmodule" ] &&
            [ ! "$here/check-kernel-profile.sh" -nt "$sil" ] &&
            [ ! "$here/embedded-modules.sh" -nt "$sil" ] &&
            [ -z "$(find "$tarwin/$path" -type f -newer "$sil" -print -quit)" ]
        then
            fresh=1
            for file in $generated; do
                [ ! "$file" -nt "$sil" ] || fresh=
            done
        else
            fresh=
        fi
        if [ -z "$fresh" ]; then
            # shellcheck disable=SC2086
            emit_sil "$module" "$path" ${package:+-package-name $package} $generated
            stale=1
        fi
        printf '%s\n' --module "$module" --sil "$sil" >>"$arguments"
        # shellcheck disable=SC2086
        for file in "$tarwin/$path"/*.swift $generated; do
            [ -f "$file" ] && printf '%s\n' --source "$file" >>"$arguments"
        done
    done <<EOF_MODULES
$(recovery_modules)
EOF_MODULES

    # The composition is a module of the recovery kernel too. Its externs stay
    # undefined here; the profile check needs only their calls in SIL.
    if [ -n "$stale" ] || [ ! -f "$dir/RecoveryGate.sil" ] ||
        [ -n "$(find "$here/EmbeddedComposition" -type f -newer "$dir/RecoveryGate.sil" -print -quit 2>/dev/null)" ]
    then
        # shellcheck disable=SC2086
        nice -n 10 "$compiler" \
            -target "$target" -wmo -parse-as-library \
            -strict-memory-safety -warnings-as-errors \
            -enable-experimental-feature Embedded \
            -enable-experimental-feature Extern \
            -enable-experimental-feature RawLayout \
            -enable-experimental-feature Volatile \
            -enable-builtin-module \
            -I "$dir" -module-name RecoveryGate \
            -emit-silgen -Xllvm -sil-print-debuginfo \
            "$here/EmbeddedComposition"/*.swift -o "$dir/RecoveryGate.sil.new" \
            >"$dir/RecoveryGate.sil.log" 2>&1 || {
                cat "$dir/RecoveryGate.sil.log" >&2
                echo "$target: the recovery composition could not be lowered for the kernel-profile check" >&2
                rm -f "$dir/RecoveryGate.sil.new"
                exit 1
            }
        mv "$dir/RecoveryGate.sil.new" "$dir/RecoveryGate.sil"
    fi
    printf '%s\n' --module RecoveryGate --sil "$dir/RecoveryGate.sil" >>"$arguments"
    for file in "$here/EmbeddedComposition"/*.swift; do
        printf '%s\n' --source "$file" >>"$arguments"
    done

    status=0
    # Paths hold no newline; one argument a line keeps any other character.
    ( IFS='
'
      set -f
      # shellcheck disable=SC2046
      "$tool" $(cat "$arguments") ) 2>"$dir/kernel-profile.log" || status=$?
    case $status in
        0) ;;
        1)
            # kernel-profile.pending names diagnostics files outside this
            # package already had on main. Anything else, or a diagnostic
            # that names no file, refuses the recovery kernel.
            awk -v packages="$packages/" -v pending="$here/kernel-profile.pending" -v arch="$target" '
                BEGIN {
                    while ((getline line < pending) > 0) {
                        sub(/[ \t]*#.*/, "", line)
                        if (line != "") listed[line] = 1
                    }
                }
                /(^|: )error: / {
                    file = $0
                    if (file ~ /^[^:]*:[0-9]+:[0-9]+: error: /) {
                        sub(/:[0-9]+:[0-9]+: error: .*/, "", file)
                        while (sub(/\/[^\/]+\/\.\.\//, "/", file)) { }
                        if (index(file, packages) == 1) file = substr(file, length(packages) + 1)
                        if (file in listed) { count++; seen[file] = 1; next }
                    }
                    print; refused = 1
                }
                END {
                    files = 0
                    for (file in seen) files++
                    if (count) printf "recovery kernel profile: %d diagnostics in %d files listed in kernel-profile.pending are NOT YET REFUSED\n", count, files
                    exit refused ? 1 : 0
                }' "$dir/kernel-profile.log" >&2 || {
                echo "$target: the recovery kernel breaks the kernel profile (Tarwin §8.1); all diagnostics in $dir/kernel-profile.log" >&2
                exit 1
            } ;;
        *)
            cat "$dir/kernel-profile.log" >&2
            exit 1 ;;
    esac
    echo "$target: recovery kernel profile holds"
done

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

. "$here/embedded-modules.sh"

for target in ${TARGETS:-aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi}; do
    dir=$out/$target
    mkdir "$dir"
    compile_recovery_modules
    echo "$target: TarwinPanicRecovery and the modules it joins compile in no-allocation Embedded Swift"

    # The program itself. It and the operations under it are generic, so
    # the module's object holds none of their code: Embedded Swift emits a
    # generic function where it is used with concrete types. The composition
    # in `EmbeddedComposition` is that use, with what only a device has
    # left as the C symbols `recovery_gate_device_*`.
    nice -n 10 "$compiler" \
        -target "$target" -wmo -Osize -no-allocations -parse-as-library \
        -strict-memory-safety -warnings-as-errors \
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
        manifest_authentic boot_set_claims check_credential discard_user_data memory_base \
        memory_bytes memory_virtual link_receive link_send
    do
        grep -Fxq "recovery_gate_device_$part" "$dir/undefined" || {
            echo "$target: the linked program never uses the device's $part" >&2; exit 1; }
    done
    echo "$target: linked; only the device's parts, the kernel's C memory routines and its stack protector are left to supply"
done

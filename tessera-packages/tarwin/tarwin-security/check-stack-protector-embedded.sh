#!/bin/sh
# Check the kernel stack protector as a build property (Tarwin.md section
# 25.2) for every kernel target:
#   1. the kernel security module, compiled with the stack-protector runtime,
#      defines the guard and the failure entry;
#   2. a kernel frame holding a stack buffer, compiled with the kernel flags
#      given in KERNEL_SWIFT_FLAGS (default: this package's kernel flags),
#      compares against that guard;
#   3. linking the two leaves no stack-protector symbol unresolved.
# A flag set that turns the protector off fails step 2. It is not a
# linked-kernel proof: the kernel build runs it with its own flags.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-swiftc}
tools=$(dirname -- "$(command -v "$compiler")")
nm=${NM:-$tools/llvm-nm}
linker=${LD:-$tools/ld.lld}
flags=${KERNEL_SWIFT_FLAGS:--wmo -O -no-allocations}
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    # shellcheck disable=SC2086
    "$compiler" -target "$target" $flags -parse-as-library \
        -enable-experimental-feature Embedded -enable-experimental-feature Extern \
        -module-name TarwinSecurityCoreEmbedded -c \
        "$root/Sources/TarwinSecurity"/*.swift \
        "$root/stack-protector/StackProtectorRuntime.swift" \
        -o "$out/runtime-$target.o"
    "$nm" --defined-only "$out/runtime-$target.o" > "$out/runtime-$target.sym"
    grep -Eq ' [BDbd] __stack_chk_guard$' "$out/runtime-$target.sym" || {
        echo "$target: the runtime does not define __stack_chk_guard" >&2; exit 1; }
    grep -Eq ' T __stack_chk_fail$' "$out/runtime-$target.sym" || {
        echo "$target: the runtime does not define __stack_chk_fail" >&2; exit 1; }

    # shellcheck disable=SC2086
    "$compiler" -target "$target" $flags -parse-as-library \
        -enable-experimental-feature Embedded \
        -module-name TarwinStackProtectorProbe -c \
        "$root/stack-protector/Probe.swift" -o "$out/probe-$target.o"
    "$nm" --undefined-only "$out/probe-$target.o" > "$out/probe-$target.sym"
    for symbol in __stack_chk_guard __stack_chk_fail; do
        grep -Eq " U $symbol\$" "$out/probe-$target.sym" || {
            echo "$target: a kernel frame with a stack buffer is not protected ($symbol unused)" >&2
            exit 1; }
    done

    "$linker" -r "$out/runtime-$target.o" "$out/probe-$target.o" -o "$out/linked-$target.o"
    if "$nm" --undefined-only "$out/linked-$target.o" | grep -q '__stack_chk_'; then
        echo "$target: stack-protector symbols stay unresolved after linking" >&2; exit 1
    fi
    echo "Stack protector checked: $target"
done

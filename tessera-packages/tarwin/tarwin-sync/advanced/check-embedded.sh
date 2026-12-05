#!/bin/sh
# Compile the advanced synchronization primitives in the kernel's
# no-allocation Embedded Swift profile on every Tarwin target. TarwinSync is
# built as a dependency module first, exactly as the package composition uses
# it; TarwinSyncAdvanced itself is compiled with strict memory safety.
# Tarwin section 8.1: the module is kernel code, so it is additionally held
# to the kernel profile as TarwinSync is (decision SY-027): TARWIN-K0001
# context discipline, TARWIN-K0003 unsafe invariants and the recursion bound
# through tarwin-kernel-check on its SIL, no unwind tables in any target's
# object and no floating-point or vector register in the aarch64 object.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
kcore=$(CDPATH= cd -- "$root/../../kcore" && pwd)
compiler=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

if [ -n "${TARWIN_KERNEL_CHECK_TOOL:-}" ]; then
    tool=$TARWIN_KERNEL_CHECK_TOOL
else
    scratch=${TARWIN_KERNEL_CHECK_SCRATCH:-$out/build}
    nice -n 10 swift build -j 2 --package-path "$kcore" --scratch-path "$scratch" \
        --product tarwin-kernel-check >"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
    tool=$(swift build --package-path "$kcore" --scratch-path "$scratch" --show-bin-path)/tarwin-kernel-check
fi

set --
for file in "$root"/Sources/TarwinSyncAdvanced/*.swift; do set -- "$@" --source "$file"; done

compile_one() {
    module=$1
    directory=$2
    target=$3
    stage=$4
    shift 4
    nice -n 10 "$compiler" -target "$target" \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature Volatile \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -no-allocations -wmo -Osize -parse-as-library \
        -module-name "$module" -I "$stage" \
        -emit-module -emit-module-path "$stage/$module.swiftmodule" \
        -emit-object -o "$stage/$module.o" "$@" "$directory"/*.swift
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    stage=$out/$target
    mkdir "$stage"
    compile_one TarwinSync "$root/../Sources/TarwinSync" "$target" "$stage" \
        -strict-memory-safety
    compile_one TarwinSyncAdvanced "$root/Sources/TarwinSyncAdvanced" "$target" "$stage" \
        -strict-memory-safety
    echo "$target: TarwinSyncAdvanced compiles in no-allocation Embedded Swift"

    mkdir "$stage/order"
    nice -n 10 "$compiler" -target "$target" \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature Volatile \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -no-allocations -wmo -Osize -parse-as-library -D TARWIN_LOCK_ORDER \
        -strict-memory-safety \
        -module-name TarwinSync -I "$stage" \
        -emit-module -emit-module-path "$stage/order/TarwinSync.swiftmodule" \
        -emit-object -o "$stage/order/TarwinSync.o" "$root"/../Sources/TarwinSync/*.swift
    nice -n 10 "$compiler" -target "$target" \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature Volatile \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -no-allocations -wmo -Osize -parse-as-library -D TARWIN_LOCK_ORDER \
        -strict-memory-safety \
        -module-name TarwinSyncAdvanced -I "$stage/order" \
        -emit-module -emit-module-path "$stage/order/TarwinSyncAdvanced.swiftmodule" \
        -emit-object -o "$stage/order/TarwinSyncAdvanced.o" "$root"/Sources/TarwinSyncAdvanced/*.swift
    echo "$target: TarwinSyncAdvanced compiles with lock-order validation"

    # TARWIN-K0001, TARWIN-K0003 and the recursion bound on the module's SIL,
    # exactly as tests/check-kernel-profile.sh holds TarwinSync.
    nice -n 10 "$compiler" -target "$target" \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature Volatile \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -wmo -parse-as-library -strict-memory-safety \
        -module-name TarwinSyncAdvanced -I "$stage" \
        -emit-silgen -Xllvm -sil-print-debuginfo \
        -o "$stage/advanced.sil" "$root"/Sources/TarwinSyncAdvanced/*.swift \
        2>"$stage/advanced.sil.log" || { cat "$stage/advanced.sil.log" >&2; exit 1; }
    # Strict memory safety makes the compiler demand `unsafe` on every unsafe
    # construct, so a warning here is an unmarked one TARWIN-K0003 could not see.
    if grep -F 'StrictMemorySafety' "$stage/advanced.sil.log" >/dev/null; then
        cat "$stage/advanced.sil.log" >&2
        echo "TarwinSyncAdvanced ($target) has unsafe constructs not marked \`unsafe\`" >&2
        exit 1
    fi
    "$tool" --module TarwinSyncAdvanced --sil "$stage/advanced.sil" "$@"

    # Rules 2 and 4 on the machine code, compiled the way a kernel object is.
    case $target in
        aarch64-*) set_regs="-Xcc -mgeneral-regs-only" ;;
        *) set_regs= ;;
    esac
    # shellcheck disable=SC2086
    nice -n 10 "$compiler" -target "$target" \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature Volatile \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -no-allocations -wmo -Osize -parse-as-library $set_regs \
        -Xfrontend -disable-stack-protector \
        -module-name TarwinSyncAdvanced -I "$stage" \
        -c -o "$stage/advanced.kernel.o" "$root"/Sources/TarwinSyncAdvanced/*.swift \
        2>"$stage/advanced.object.log" || { cat "$stage/advanced.object.log" >&2; exit 1; }
    if llvm-objdump -h "$stage/advanced.kernel.o" | grep -E '\.eh_frame|\.gcc_except_table' >/dev/null; then
        echo "TarwinSyncAdvanced ($target) was built with unwind tables" >&2
        exit 1
    fi
    case $target in
        aarch64-*)
            llvm-objdump -d --no-show-raw-insn "$stage/advanced.kernel.o" \
                | awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' | sed 's/<[^>]*>//g' \
                | grep -E '(^|[[:space:],[{(])[vqdshbz][0-9]+([] ,.})]|$)' >"$stage/advanced.fp" || true
            if [ -s "$stage/advanced.fp" ]; then
                head -n 20 "$stage/advanced.fp" >&2
                echo "TarwinSyncAdvanced ($target) uses floating-point or vector registers" >&2
                exit 1
            fi ;;
    esac
    echo "$target: TarwinSyncAdvanced kernel profile holds"
done

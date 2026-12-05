#!/bin/sh
# Compile TarwinTimeDeep as the kernel compiles it: freestanding Embedded
# Swift with heap allocation disabled and strict memory safety, for every
# Tarwin target. check/Instance.swift instantiates the tickless composition
# and each target's architectural comparator binding. It does not link or boot.
# Tarwin section 8.1: the module is kernel code, so the check additionally
# holds its machine code to the kernel object rules: no unwind tables in any
# target's object and no floating-point or vector register in the aarch64
# object. The instantiation object is held to the same machine-code rules
# because generic Embedded Swift operations are fully represented only after
# instantiation.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
compiler=${SWIFTC:-swiftc}

if [ -n "${TARWIN_KERNEL_CHECK_TOOL:-}" ]; then
    tool=$TARWIN_KERNEL_CHECK_TOOL
else
    scratch=${TARWIN_KERNEL_CHECK_SCRATCH:-$out/build}
    nice -n 10 swift build -j 2 --package-path "$root/kcore" --scratch-path "$scratch" \
        --product tarwin-kernel-check >"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
    tool=$(swift build --package-path "$root/kcore" --scratch-path "$scratch" --show-bin-path)/tarwin-kernel-check
fi

compile_module() {
    module=$1
    path=$2
    shift 2
    nice -n 10 "$compiler" \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module "$@" \
        -I "$dir" -module-name "$module" \
        -emit-module -emit-module-path "$dir/$module.swiftmodule" \
        -c "$root/$path"/*.swift -o "$dir/$module.o" 2>"$dir/$module.log" \
        || { cat "$dir/$module.log" >&2; echo "$module ($target) did not compile" >&2; exit 1; }
}

compile_kernel_object() {
    module=$1
    path=$2
    case $target in
        aarch64-*) set_regs="-Xcc -mgeneral-regs-only" ;;
        *) set_regs= ;;
    esac
    # set_regs is either empty or exactly the two-word aarch64 compiler argument.
    # shellcheck disable=SC2086
    nice -n 10 "$compiler" \
        -target "$target" -wmo -Osize -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module -strict-memory-safety $set_regs \
        -Xfrontend -disable-stack-protector \
        -I "$dir" -module-name "$module" \
        -c "$root/$path"/*.swift -o "$dir/$module.kernel.o" 2>"$dir/$module.kernel.log" \
        || { cat "$dir/$module.kernel.log" >&2; echo "$module ($target) kernel object did not compile" >&2; exit 1; }
}

check_kernel_object() {
    module=$1
    object=$dir/$module.kernel.o
    if llvm-objdump -h "$object" | grep -E '\.eh_frame|\.gcc_except_table' >/dev/null; then
        echo "$module ($target) was built with unwind tables" >&2
        exit 1
    fi
    case $target in
        aarch64-*)
            llvm-objdump -d --no-show-raw-insn "$object" \
                | awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' | sed 's/<[^>]*>//g' \
                | grep -E '(^|[[:space:],[{(])[vqdshbz][0-9]+([] ,.})]|$)' >"$dir/$module.fp" || true
            if [ -s "$dir/$module.fp" ]; then
                head -n 20 "$dir/$module.fp" >&2
                echo "$module ($target) uses floating-point or vector registers" >&2
                exit 1
            fi ;;
    esac
}

set --
for file in "$here"/Sources/TarwinTimeDeep/*.swift; do set -- "$@" --source "$file"; done

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    dir="$out/$target"
    mkdir "$dir"
    compile_module KCore kcore/Sources/KCore
    compile_module TarwinTime tarwin-time/Sources/TarwinTime
    compile_module TarwinTimeDeep tarwin-time/deep/Sources/TarwinTimeDeep \
        -strict-memory-safety
    compile_module TarwinTimeDeepCheck tarwin-time/deep/check -strict-memory-safety
    for module in TarwinTimeDeep TarwinTimeDeepCheck; do
        if grep -F 'StrictMemorySafety' "$dir/$module.log" >/dev/null; then
            cat "$dir/$module.log" >&2
            echo "$module ($target) has unsafe constructs not marked \`unsafe\`" >&2
            exit 1
        fi
    done
    nice -n 10 "$compiler" \
        -target "$target" -wmo -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module -strict-memory-safety \
        -I "$dir" -module-name TarwinTimeDeep \
        -emit-silgen -Xllvm -sil-print-debuginfo \
        "$here"/Sources/TarwinTimeDeep/*.swift -o "$dir/deep.sil" 2>"$dir/deep.sil.log" \
        || { cat "$dir/deep.sil.log" >&2; exit 1; }
    "$tool" --module TarwinTimeDeep --sil "$dir/deep.sil" "$@"
    compile_kernel_object TarwinTimeDeep tarwin-time/deep/Sources/TarwinTimeDeep
    compile_kernel_object TarwinTimeDeepCheck tarwin-time/deep/check
    check_kernel_object TarwinTimeDeep
    check_kernel_object TarwinTimeDeepCheck
    echo "$target: TarwinTimeDeep kernel profile holds"
done

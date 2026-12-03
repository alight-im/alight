#!/bin/sh
# Compile TarwinPanicFaults the way the kernel compiles it: no-allocation
# Embedded Swift on each Tarwin target, against KCore, TarwinPanic and the
# one architecture port that target has. A kernel build sees a single port,
# so this is also what shows each port's half stands without the other two.
# The module must mark every unsafe construct, carry no unwind tables, call
# nothing but the modules it imports and the C memory functions and, on aarch64, name no
# floating-point or vector register: it runs inside a fault.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/.." && pwd)
tarwin=$(CDPATH= cd -- "$root/.." && pwd)
compiler=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
tools=$(dirname -- "$compiler")
objdump=${OBJDUMP:-$tools/llvm-objdump}
nm=${NM:-$tools/llvm-nm}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

compile() { # target, module, further swiftc arguments and sources...
    target=$1; module=$2; shift 2
    nice -n 10 "$compiler" -target "$target" \
        -enable-experimental-feature Embedded -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout -enable-experimental-feature Volatile \
        -enable-builtin-module \
        -Xfrontend -function-sections -no-allocations -wmo -Osize -parse-as-library \
        -module-name "$module" -I "$out/$target" \
        -emit-module -emit-module-path "$out/$target/$module.swiftmodule" \
        -emit-object -o "$out/$target/$module.o" "$@"
}

for pair in aarch64-none-none-elf:aarch64:Aarch64 x86_64-unknown-none-elf:x64:X64 \
    riscv64-none-none-eabi:rv64:Rv64; do
    target=${pair%%:*}; rest=${pair#*:}; port=${rest%%:*}; name=${rest#*:}
    case $target in
        aarch64-*) registers="-Xcc -mgeneral-regs-only" ;;
        *) registers= ;;
    esac
    mkdir "$out/$target"
    compile "$target" KCore "$tarwin"/kcore/Sources/KCore/*.swift
    compile "$target" "TarwinArch$name" \
        "$tarwin/tarwin-arch-$port/Sources/TarwinArch$name"/*.swift
    # shellcheck disable=SC2086
    compile "$target" TarwinPanic $registers "$root"/Sources/TarwinPanic/*.swift
    # shellcheck disable=SC2086
    compile "$target" TarwinPanicFaults $registers -strict-memory-safety \
        "$here"/Sources/TarwinPanicFaults/*.swift 2>"$out/$target/faults.log" || {
        cat "$out/$target/faults.log" >&2; exit 1; }
    if grep -F 'StrictMemorySafety' "$out/$target/faults.log" >/dev/null; then
        cat "$out/$target/faults.log" >&2
        echo "$target: TarwinPanicFaults has unsafe constructs not marked \`unsafe\`" >&2
        exit 1
    fi
    object=$out/$target/TarwinPanicFaults.o
    # The port's frame type is in the object: the build saw this target's port.
    "$nm" --defined-only "$object" | grep -F "KernelFaultFrame" >/dev/null || {
        echo "$target: TarwinPanicFaults holds no frame for the $port port" >&2; exit 1; }
    if "$objdump" -h "$object" | grep -E '\.eh_frame|\.gcc_except_table' >/dev/null; then
        echo "$target: TarwinPanicFaults was built with unwind tables" >&2; exit 1
    fi
    # Everything the module calls is defined by a module it imports: nothing
    # is left for a runtime to supply.
    "$nm" --defined-only "$out/$target/TarwinPanic.o" "$out/$target/TarwinArch$name.o" \
        "$out/$target/KCore.o" | awk 'NF >= 3 { print $NF }' | sort -u >"$out/$target/defined"
    "$nm" --undefined-only "$object" | awk '{ print $NF }' \
        | grep -Ev '^(mem(set|cpy|move|cmp)|__stack_chk_(fail|guard))$' | sort -u \
        | comm -23 - "$out/$target/defined" >"$out/$target/undefined"
    if [ -s "$out/$target/undefined" ]; then
        cat "$out/$target/undefined" >&2
        echo "$target: TarwinPanicFaults needs symbols no kernel module defines" >&2; exit 1
    fi
    case $target in
        aarch64-*)
            "$objdump" -d --no-show-raw-insn "$object" \
                | awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' | sed 's/<[^>]*>//g' \
                | grep -E '(^|[[:space:],[{(])[vqdshbz][0-9]+([] ,.})]|$)' >"$out/$target/fp" || true
            if [ -s "$out/$target/fp" ]; then
                head -n 20 "$out/$target/fp" >&2
                echo "$target: TarwinPanicFaults uses floating-point or vector registers" >&2
                exit 1
            fi ;;
    esac
    echo "$target: TarwinPanicFaults compiles in no-allocation Embedded Swift"
done

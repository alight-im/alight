#!/bin/sh
# Compile the panic-record module the way the kernel compiles it, in the
# no-allocation Embedded Swift profile on every Tarwin target, with the
# modules it joins: KCore, TarwinPanic and the files of TarwinTrace a panic
# record is made of. A panic must never reach the allocator; hosted tests
# cannot show that. The module must also mark every unsafe construct, carry
# no unwind tables and, on aarch64, name no floating-point or vector register.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/.." && pwd)
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
trace=$(CDPATH= cd -- "$root/../tarwin-trace/Sources/TarwinTrace" && pwd)
debugimage=$(CDPATH= cd -- "$root/../tarwin-trace/debug-image/Sources/TarwinDebugImage" && pwd)
compiler=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
tools=$(dirname -- "$compiler")
objdump=${OBJDUMP:-$tools/llvm-objdump}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

compile() { # target, module, further swiftc arguments and sources...
    target=$1; module=$2; shift 2
    case $target in
        aarch64-*) registers="-Xcc -mgeneral-regs-only" ;;
        *) registers= ;;
    esac
    # shellcheck disable=SC2086
    nice -n 10 "$compiler" -target "$target" \
        -enable-experimental-feature Embedded -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout -enable-builtin-module \
        -Xfrontend -function-sections -no-allocations -wmo -Osize -parse-as-library \
        $registers -module-name "$module" -I "$out/$target" \
        -emit-module -emit-module-path "$out/$target/$module.swiftmodule" \
        -emit-object -o "$out/$target/$module.o" "$@"
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    mkdir "$out/$target"
    compile "$target" KCore "$kcore"/Sources/KCore/*.swift
    compile "$target" TarwinPanic "$root"/Sources/TarwinPanic/*.swift
    # The record writer, the kernel log, the trace rings and their events:
    # the files of the trace package that import no other package.
    compile "$target" TarwinTrace \
        "$trace/Panic.swift" "$trace/PanicCapture.swift" "$trace/Recovery.swift" \
        "$trace/Diagnostics.swift" "$trace/DiagnosticReport.swift" "$trace/KernelLog.swift" \
        "$trace/LogMemory.swift" "$trace/Rings.swift" "$trace/RingMemory.swift" \
        "$trace/KernelEvents.swift" "$trace/PanicTails.swift" "$trace/CrashReport.swift"
    # The dump writer and polled device boundary are the debug-image files
    # the record module joins; hardware-specific drivers remain outside it.
    compile "$target" TarwinDebugImage \
        "$debugimage/PolledStorage.swift" "$debugimage/KernelDump.swift" \
        "$debugimage/KernelDumpMemoryPlan.swift"
    compile "$target" TarwinPanicRecord -strict-memory-safety \
        "$here"/Sources/TarwinPanicRecord/*.swift 2>"$out/$target/record.log" || {
        cat "$out/$target/record.log" >&2; exit 1; }
    # Strict memory safety makes the compiler demand `unsafe` on every unsafe
    # construct: a warning here is one written without its invariant.
    if grep -F 'StrictMemorySafety' "$out/$target/record.log" >/dev/null; then
        cat "$out/$target/record.log" >&2
        echo "$target: TarwinPanicRecord has unsafe constructs not marked \`unsafe\`" >&2
        exit 1
    fi
    if "$objdump" -h "$out/$target/TarwinPanicRecord.o" \
        | grep -E '\.eh_frame|\.gcc_except_table' >/dev/null
    then
        echo "$target: TarwinPanicRecord was built with unwind tables" >&2; exit 1
    fi
    case $target in
        aarch64-*)
            "$objdump" -d --no-show-raw-insn "$out/$target/TarwinPanicRecord.o" \
                | awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' | sed 's/<[^>]*>//g' \
                | grep -E '(^|[[:space:],[{(])[vqdshbz][0-9]+([] ,.})]|$)' >"$out/$target/fp" || true
            if [ -s "$out/$target/fp" ]; then
                head -n 20 "$out/$target/fp" >&2
                echo "$target: TarwinPanicRecord uses floating-point or vector registers" >&2
                exit 1
            fi ;;
    esac
    echo "$target: TarwinPanicRecord compiles in no-allocation Embedded Swift"
done

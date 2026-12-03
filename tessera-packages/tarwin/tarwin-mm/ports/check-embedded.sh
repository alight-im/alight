#!/bin/sh
# Compile TarwinMMPorts as freestanding Embedded Swift with heap allocation
# disabled and strict memory safety, for every Tarwin target, each over its
# own architecture package. The aarch64 heap binding is kernel code only, so
# a hosted build does not compile it; this does. It does not link or boot:
# `tests/TaggedHeapProbe/run.sh` runs the tagged heap on a machine that
# enforces tags.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
compiler=${SWIFTC:-swiftc}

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
        || { cat "$dir/$module.log" >&2; exit 1; }
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    dir="$out/$target"
    mkdir "$dir"
    compile_module KCore kcore/Sources/KCore
    compile_module TarwinMM tarwin-mm/Sources/TarwinMM
    case $target in
        aarch64-*)
            compile_module TarwinArchAarch64 tarwin-arch-aarch64/Sources/TarwinArchAarch64 ;;
        x86_64-*)
            compile_module TarwinArchX64 tarwin-arch-x64/Sources/TarwinArchX64 ;;
        riscv64-*)
            compile_module TarwinArchRv64 tarwin-arch-rv64/Sources/TarwinArchRv64 ;;
    esac
    compile_module TarwinMMPorts tarwin-mm/ports/Sources/TarwinMMPorts -strict-memory-safety
    if grep -F 'StrictMemorySafety' "$dir/TarwinMMPorts.log" >/dev/null; then
        cat "$dir/TarwinMMPorts.log" >&2
        echo "TarwinMMPorts ($target) has unsafe constructs not marked \`unsafe\`" >&2
        exit 1
    fi
    echo "Compiled TarwinMMPorts: $target"
done

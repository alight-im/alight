#!/bin/sh
# Compile the architecture entropy adapters as freestanding Embedded Swift
# with heap allocation disabled, for every Tarwin target. The host build
# covers the portable adapters; this gate covers the architectural leaves
# that exist only in a kernel image. It does not link or boot a kernel.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-swiftc}
. "$root/conformance/swiftq.sh"

compile_module() {
    module=$1
    path=$2
    shift 2
    tarwin_conformance_swiftq "$compiler" \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-experimental-feature Volatile \
        -enable-builtin-module "$@" \
        -I "$dir" -module-name "$module" \
        -emit-module -emit-module-path "$dir/$module.swiftmodule" \
        -c "$root/$path"/*.swift -o "$dir/$module.o"
}

compile_adapter() {
    file=$1
    tarwin_conformance_swiftq "$compiler" \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-experimental-feature Volatile \
        -enable-builtin-module \
        -I "$dir" -module-name TarwinArchEntropy \
        -emit-module -emit-module-path "$dir/TarwinArchEntropy.swiftmodule" \
        -c "$root/tarwin-security/random/Sources/TarwinArchEntropy/$file" \
        -o "$dir/TarwinArchEntropy.o"
}

for pair in aarch64-none-none-elf:aarch64:Aarch64 x86_64-unknown-none-elf:x64:X64 \
    riscv64-none-none-eabi:rv64:Rv64; do
    target=${pair%%:*}
    rest=${pair#*:}
    dir="$out/$target"
    mkdir "$dir"
    compile_module KCore kcore/Sources/KCore
    compile_module "TarwinArch${rest#*:}" \
        "tarwin-arch-${rest%%:*}/Sources/TarwinArch${rest#*:}" -strict-memory-safety
    compile_module TarwinRandomCore tarwin-security/random/Sources/TarwinRandomCore
    case ${rest%%:*} in
        aarch64) adapter=Aarch64Entropy.swift ;;
        x64) adapter=X64Entropy.swift ;;
        rv64) adapter=Rv64Entropy.swift ;;
    esac
    compile_adapter "$adapter"
    echo "Compiled TarwinArchEntropy: $target"
done

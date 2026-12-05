#!/bin/sh
# Compile TarwinLoaderMemory and the modules it joins as freestanding
# Embedded Swift with heap allocation disabled, for every Tarwin target. A
# change that type-checks on the host but cannot enter the kernel image fails
# here. The probes in embedded-probes hold one concrete use of each generic
# composition, because a generic body is checked for allocation only where it
# is specialized; they are part of no product. This does not link or boot a
# kernel.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${EMBEDDED_SWIFTC:-${SWIFTC:-swiftc}}

compile_module() {
    module=$1
    path=$2
    nice -n 10 "$compiler" \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -I "$dir" -module-name "$module" \
        -emit-module -emit-module-path "$dir/$module.swiftmodule" \
        -c "$root/$path"/*.swift -o "$dir/$module.o"
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    dir="$out/$target"
    mkdir "$dir"
    compile_module KCore kcore/Sources/KCore
    compile_module TarwinSecurity tarwin-security/Sources/TarwinSecurity
    compile_module TarwinSecurityKernel tarwin-security/security-kernel/Sources/TarwinSecurityKernel
    compile_module TarwinLoader tarwin-loader/Sources/TarwinLoader
    compile_module TarwinLoaderLinking tarwin-loader/linking/Sources/TarwinLoaderLinking
    compile_module TarwinLoaderKernel tarwin-loader/loader-kernel/Sources/TarwinLoaderKernel
    compile_module TarwinMM tarwin-mm/Sources/TarwinMM
    # The memory module is terminal here: its probes are compiled into it,
    # as the linking gate does, so every generic composition is checked at
    # one specialization.
    nice -n 10 "$compiler" \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -I "$dir" -module-name TarwinLoaderMemory \
        -c \
        "$root/tarwin-loader/loader-memory/Sources/TarwinLoaderMemory"/*.swift \
        "$root/tarwin-loader/loader-memory/embedded-probes"/*.swift \
        -o "$dir/TarwinLoaderMemory.o"
    echo "Compiled TarwinLoaderMemory: $target"
done

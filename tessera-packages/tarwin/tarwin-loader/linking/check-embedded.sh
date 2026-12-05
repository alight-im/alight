#!/bin/sh
# Compile TarwinLoaderLinking as allocation-free Embedded Swift for every
# kernel target: whole-image linkage validation, module dependency planning,
# closure-wide validation, batch closure symbol resolution and withdrawal,
# and the validated-linkage binding wrappers. The probes in embedded-probes
# hold one concrete use of each generic wrapper, because a generic body is
# checked for allocation only where it is specialized; they are part of no
# product. This does not link or boot a kernel.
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
    compile_module TarwinSecurity tarwin-security/Sources/TarwinSecurity
    compile_module TarwinLoader tarwin-loader/Sources/TarwinLoader
    # The linking module is terminal here: its probes are compiled into it,
    # as the loader core's gate does, so every generic wrapper is checked at
    # one specialization.
    nice -n 10 "$compiler" \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -I "$dir" -module-name TarwinLoaderLinking \
        -c \
        "$root/tarwin-loader/linking/Sources/TarwinLoaderLinking"/*.swift \
        "$root/tarwin-loader/linking/embedded-probes"/*.swift \
        -o "$dir/TarwinLoaderLinking.o"
    echo "Compiled TarwinLoaderLinking: $target"
done

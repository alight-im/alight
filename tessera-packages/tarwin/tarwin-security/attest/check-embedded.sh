#!/bin/sh
# Compile TarwinAttest and the kernel modules it joins as freestanding
# Embedded Swift with heap allocation disabled, for every Tarwin target. The
# gate covers the PCR state, measured-boot verification and attestation state;
# it does not link or boot a kernel.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-swiftc}

compile_module() {
    module=$1
    path=$2
    nice -n 10 "$compiler" \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-experimental-feature Volatile \
        -enable-builtin-module \
        -I "$dir" -module-name "$module" \
        -emit-module -emit-module-path "$dir/$module.swiftmodule" \
        -c "$root/$path"/*.swift -o "$dir/$module.o"
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    dir="$out/$target"
    mkdir "$dir"
    compile_module KCore kcore/Sources/KCore
    compile_module TarwinBoot tarwin-boot/Sources/TarwinBoot
    compile_module TarwinSecurity tarwin-security/Sources/TarwinSecurity
    compile_module TarwinAttest tarwin-security/attest/Sources/TarwinAttest
    echo "Compiled TarwinAttest: $target"
done

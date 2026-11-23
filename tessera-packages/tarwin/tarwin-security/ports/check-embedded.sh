#!/bin/sh
# Compile TarwinSecurityPorts as freestanding Embedded Swift with heap
# allocation disabled, for every Tarwin target, against that target's
# architecture package. The ports are kernel code only, so a hosted build
# does not compile them; this does. It does not link or boot a kernel:
# `../tests/SecurityExecutionProbe/run.sh` runs the ports on each ISA.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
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
        -c "$root/$path"/*.swift -o "$dir/$module.o"
}

for pair in aarch64-none-none-elf:aarch64:Aarch64 x86_64-unknown-none-elf:x64:X64 \
    riscv64-none-none-eabi:rv64:Rv64; do
    target=${pair%%:*}
    rest=${pair#*:}
    dir="$out/$target"
    mkdir "$dir"
    compile_module KCore kcore/Sources/KCore
    compile_module TarwinSecurity tarwin-security/Sources/TarwinSecurity
    compile_module TarwinSecurityKernel \
        tarwin-security/security-kernel/Sources/TarwinSecurityKernel
    compile_module "TarwinArch${rest#*:}" \
        "tarwin-arch-${rest%%:*}/Sources/TarwinArch${rest#*:}" -strict-memory-safety
    compile_module TarwinSecurityPorts \
        tarwin-security/ports/Sources/TarwinSecurityPorts -strict-memory-safety
    echo "Compiled TarwinSecurityPorts: $target"
done

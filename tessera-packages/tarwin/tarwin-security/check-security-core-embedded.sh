#!/bin/sh
# Compile the complete allocation-free kernel security module as Embedded
# Swift for every kernel target. This covers hardening admission, speculative
# mitigation lookup, canonical entitlement admission and operation decisions,
# sandbox authority, IOMMU grant evidence, user-copy gating, protected-data
# gating, executable mapping policy, key objects, volume keys, measurements,
# cryptography, speculation-safe reference tables and train revocation lookup. The source glob is deliberate:
# every file in the kernel module is part of this gate, so a new security file
# cannot accidentally sit outside the no-allocation proof. It is not a
# linked-kernel proof.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-swiftc}
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    "$compiler" -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded -enable-experimental-feature Extern \
        -enable-builtin-module \
        -module-name TarwinSecurityCoreEmbedded \
        -c \
        "$root/Sources/TarwinSecurity"/*.swift \
        -o "$out/security-core-$target.o"
    echo "Compiled security core: $target"
done

#!/bin/sh
# Compile the allocation-free revocation-wire boundary as Embedded Swift for
# every kernel target. This does not compile the whole security package or
# establish a native boot; it is the targeted proof that train revocation
# lookup itself has no implicit allocation or host-runtime dependency.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-swiftc}
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    "$compiler" -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded -enable-experimental-feature Extern \
        -module-name TarwinSecurityWire \
        -c \
        "$root/Sources/TarwinSecurity/TrainVersion.swift" \
        "$root/Sources/TarwinSecurity/CodeImage.swift" \
        "$root/Sources/TarwinSecurity/Trust.swift" \
        "$root/Sources/TarwinSecurity/MemoryDisjoint.swift" \
        "$root/Sources/TarwinSecurity/RevocationWire.swift" \
        -o "$out/revocation-wire-$target.o"
    echo "Compiled revocation wire: $target"
done

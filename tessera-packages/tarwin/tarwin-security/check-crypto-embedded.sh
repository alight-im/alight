#!/bin/sh
# Compile the kernel cryptographic primitives as Embedded Swift for every
# kernel target. These are the pure verification/digest primitives used by
# image admission and key operations; the check proves that the hot security
# boundary has no implicit allocation or host-runtime dependency. It is not a
# linked-kernel or side-channel conformance proof.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-swiftc}
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    "$compiler" -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded -enable-experimental-feature Extern \
        -module-name TarwinCryptoEmbedded \
        -c \
        "$root/Sources/TarwinSecurity/SHA256.swift" \
        "$root/Sources/TarwinSecurity/SHA512.swift" \
        "$root/Sources/TarwinSecurity/SHAKE.swift" \
        "$root/Sources/TarwinSecurity/MLDSA65.swift" \
        "$root/Sources/TarwinSecurity/Ed25519.swift" \
        "$root/Sources/TarwinSecurity/Ed25519Signing.swift" \
        "$root/Sources/TarwinSecurity/MLDSA65Signing.swift" \
        -o "$out/crypto-$target.o"
    echo "Compiled security crypto: $target"
done

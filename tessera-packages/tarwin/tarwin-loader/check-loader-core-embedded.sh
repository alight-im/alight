#!/bin/sh
# Compile the complete kernel loader module as allocation-free Embedded Swift
# for every kernel target. This covers ELF64 structural admission, the Tessera
# section inventory, TLD1 loader-record validation and destination overlap
# analysis, RELR and authenticated relocations, import and runtime slots,
# dispatch selection, static TLS offsets, CPU feature bytes, segment staging,
# placement/TLS reservations, page sharing and protection plans, the fixed
# per-train sharing-cache index, BLAKE3 page-in integrity before executable
# publication, trap/unwind table validation in caller-owned scratch, complete
# binding-installation composition, certificate-chain structure/signature
# obligation validation, canonical revocation-wire enforcement at load,
# hybrid Ed25519/ML-DSA-65 signature verification, the sealed initializer
# invocation plan, eager dependency ordering, early user and kernel image
# installation, and target/train/entitlement/revocation/signer execution
# admission. The source glob is deliberate: every file in the kernel module is
# part of this gate, so a new loader file cannot accidentally sit outside the
# no-allocation proof. It is not a linked-kernel proof.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-swiftc}
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    # TrainAdmission consumes the security package's train-version boundary
    # and the loader's revocation path consumes its signer-role and canonical
    # revocation-wire boundaries. Compile exactly that fixed-value module
    # surface first; variable-length security-service evidence is not part of
    # the loader core.
    "$compiler" -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded -enable-experimental-feature Extern \
        -module-name TarwinSecurity \
        -emit-module -emit-module-path "$out/TarwinSecurity.swiftmodule" \
        -c \
        "$root/../tarwin-security/Sources/TarwinSecurity/TrainVersion.swift" \
        "$root/../tarwin-security/Sources/TarwinSecurity/CodeImage.swift" \
        "$root/../tarwin-security/Sources/TarwinSecurity/Trust.swift" \
        "$root/../tarwin-security/Sources/TarwinSecurity/RevocationWire.swift" \
        "$root/../tarwin-security/Sources/TarwinSecurity/Revocation.swift" \
        "$root/../tarwin-security/Sources/TarwinSecurity/SHA512.swift" \
        "$root/../tarwin-security/Sources/TarwinSecurity/SHAKE.swift" \
        "$root/../tarwin-security/Sources/TarwinSecurity/MLDSA65.swift" \
        "$root/../tarwin-security/Sources/TarwinSecurity/Ed25519.swift" \
        "$root/../tarwin-security/Sources/TarwinSecurity/CanonicalEntitlements.swift" \
        -o "$out/security-$target.o"
    "$compiler" -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded -enable-experimental-feature Extern \
        -I "$out" \
        -module-name TarwinLoaderCoreEmbedded \
        -c \
        "$root/Sources/TarwinLoader"/*.swift \
        -o "$out/loader-core-$target.o"
    echo "Compiled loader core: $target"
done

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
# installation, target/train/entitlement/revocation/signer execution
# admission, and page-in of compile-service sealed code objects. The source glob is deliberate: every file in the kernel module is
# part of this gate, so a new loader file cannot accidentally sit outside the
# no-allocation proof. It is not a linked-kernel proof.
# A generic type is only checked where it is specialized, so `embedded-probes`
# holds one concrete use of each generic piece of the core: process-image
# loading and first-user-thread entry admission, image-trust judgement
# memory, complete plain/AArch64 binding installation, and both protected
# code-signing page-in forms. The probes are compiled with the module here
# and are part of no product.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${EMBEDDED_SWIFTC:-${SWIFTC:-swiftc}}
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    # The loader imports the kernel security module: train versions, signer
    # roles, revocation, signature verification and sealed code objects.
    # Compile that whole module first, as its own gate does; the
    # variable-length evidence of TarwinSecurityService is a separate module
    # and not part of the loader core.
    "$compiler" -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded -enable-experimental-feature Extern \
        -module-name TarwinSecurity \
        -emit-module -emit-module-path "$out/TarwinSecurity.swiftmodule" \
        -c \
        "$root/../tarwin-security/Sources/TarwinSecurity"/*.swift \
        -o "$out/security-$target.o"
    "$compiler" -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded -enable-experimental-feature Extern \
        -I "$out" \
        -module-name TarwinLoaderCoreEmbedded \
        -c \
        "$root/Sources/TarwinLoader"/*.swift \
        "$root/embedded-probes"/*.swift \
        -o "$out/loader-core-$target.o"
    echo "Compiled loader core: $target"
done

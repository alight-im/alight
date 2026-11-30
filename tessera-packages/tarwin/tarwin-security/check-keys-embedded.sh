#!/bin/sh
# Compile the kernel key-object and encrypted-volume key boundary as Embedded
# Swift for every kernel target. This covers opaque nonexportable key state,
# boot measurement binding, the kernel keyring and its cryptography, volume
# derivation contexts and XTS tweaks; it is
# the targeted proof that this kernel-resident boundary has no implicit
# allocation or host-runtime dependency, not a linked-kernel proof.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-swiftc}
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    "$compiler" -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded -enable-experimental-feature Extern \
        -module-name TarwinKeysEmbedded \
        -c \
        "$root/Sources/TarwinSecurity/Measurements.swift" \
        "$root/Sources/TarwinSecurity/Keys.swift" \
        "$root/Sources/TarwinSecurity/VolumeKeys.swift" \
        "$root/Sources/TarwinSecurity/Keyring.swift" \
        "$root/Sources/TarwinSecurity/MemoryDisjoint.swift" \
        "$root/Sources/TarwinSecurity/SealedStorage.swift" \
        "$root/Sources/TarwinSecurity/SpeculativeIndex.swift" \
        "$root/Sources/TarwinSecurity/KeyDerivation.swift" \
        "$root/Sources/TarwinSecurity/AES256.swift" \
        "$root/Sources/TarwinSecurity/SHA256.swift" \
        "$root/Sources/TarwinSecurity/SHA512.swift" \
        "$root/Sources/TarwinSecurity/Ed25519.swift" \
        "$root/Sources/TarwinSecurity/Ed25519Signing.swift" \
        "$root/Sources/TarwinSecurity/SHAKE.swift" \
        "$root/Sources/TarwinSecurity/MLDSA65.swift" \
        "$root/Sources/TarwinSecurity/MLDSA65Signing.swift" \
        "$root/Sources/TarwinSecurity/DeviceSignature.swift" \
        -o "$out/keys-$target.o"
    echo "Compiled security keys: $target"
done

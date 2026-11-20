#!/bin/sh
# Compile the allocation-free kernel security-core boundary as Embedded Swift
# for every kernel target. This covers hardening admission, speculative
# mitigation lookup, canonical entitlement admission, sandbox authority,
# IOMMU grant evidence, user-copy gating, protected-data gating, executable
# mapping policy and train revocation lookup. It is not a linked-kernel proof;
# it is the targeted proof that these kernel-resident decisions have no
# implicit allocation or host-runtime dependency.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-swiftc}
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    "$compiler" -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded -enable-experimental-feature Extern \
        -module-name TarwinSecurityCoreEmbedded \
        -c \
        "$root/Sources/TarwinSecurity/TrainVersion.swift" \
        "$root/Sources/TarwinSecurity/CodeImage.swift" \
        "$root/Sources/TarwinSecurity/Trust.swift" \
        "$root/Sources/TarwinSecurity/RevocationWire.swift" \
        "$root/Sources/TarwinSecurity/Hardening.swift" \
        "$root/Sources/TarwinSecurity/SecurityEnforcement.swift" \
        "$root/Sources/TarwinSecurity/IommuSecurity.swift" \
        "$root/Sources/TarwinSecurity/GatedWriter.swift" \
        "$root/Sources/TarwinSecurity/ProtectedMapping.swift" \
        "$root/Sources/TarwinSecurity/UserCopyGate.swift" \
        "$root/Sources/TarwinSecurity/CpuMitigationTable.swift" \
        "$root/Sources/TarwinSecurity/ExecutableMappings.swift" \
        "$root/Sources/TarwinSecurity/CanonicalEntitlements.swift" \
        "$root/Sources/TarwinSecurity/SandboxAuthority.swift" \
        -o "$out/security-core-$target.o"
    echo "Compiled security core: $target"
done

#!/bin/sh
# Compile the kernel loader's allocation-free image staging and record boundary
# as Embedded Swift for every kernel target. This covers ELF64 structural
# admission, the Tessera section inventory, TLD1 loader-record validation and
# destination overlap analysis, RELR and authenticated relocations, import and
# runtime slots, dispatch selection, static TLS offsets, CPU feature bytes,
# segment staging, placement/TLS reservations, page sharing and protection
# plans, the fixed per-train sharing-cache index, and the BLAKE3 page-in
# integrity state used before executable publication, trap/unwind table
# validation in caller-owned scratch, complete binding-installation
# composition, certificate-chain
# structure/signature obligation validation, canonical revocation-wire
# enforcement at load, hybrid Ed25519/ML-DSA-65 signature verification,
# the sealed initializer invocation plan, eager dependency ordering, and
# target/train/entitlement/revocation/signer execution admission.
# It is not a linked-kernel proof; it is the targeted proof that these
# load-time decisions have no implicit allocation or host-runtime dependency.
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
        "$root/Sources/TarwinLoader/Image.swift" \
        "$root/Sources/TarwinLoader/Blake3.swift" \
        "$root/Sources/TarwinLoader/MemoryExtents.swift" \
        "$root/Sources/TarwinLoader/DERFixedBytes.swift" \
        "$root/Sources/TarwinLoader/CertificateAlgorithms.swift" \
        "$root/Sources/TarwinLoader/CertificatePurpose.swift" \
        "$root/Sources/TarwinLoader/X509Certificate.swift" \
        "$root/Sources/TarwinLoader/CertificateChain.swift" \
        "$root/Sources/TarwinLoader/RevocationAdmission.swift" \
        "$root/Sources/TarwinLoader/RevocationAdmissionWire.swift" \
        "$root/Sources/TarwinLoader/HybridSignatureVerification.swift" \
        "$root/Sources/TarwinLoader/CertificateSignatureVerification.swift" \
        "$root/Sources/TarwinLoader/ImageInitializers.swift" \
        "$root/Sources/TarwinLoader/ImageDependencyPlan.swift" \
        "$root/Sources/TarwinLoader/PageIntegrity.swift" \
        "$root/Sources/TarwinLoader/PinnedPage.swift" \
        "$root/Sources/TarwinLoader/ImageDigest.swift" \
        "$root/Sources/TarwinLoader/HybridEnvelopeLayout.swift" \
        "$root/Sources/TarwinLoader/NativePageIndex.swift" \
        "$root/Sources/TarwinLoader/NativeExecutableSegment.swift" \
        "$root/Sources/TarwinLoader/NativeCodeFaultState.swift" \
        "$root/Sources/TarwinLoader/ImageExceptionTables.swift" \
        "$root/Sources/TarwinLoader/AuthenticatedRelocations.swift" \
        "$root/Sources/TarwinLoader/ELF64.swift" \
        "$root/Sources/TarwinLoader/ELFSections.swift" \
        "$root/Sources/TarwinLoader/RuntimeIdentifiers.swift" \
        "$root/Sources/TarwinLoader/LoaderRecords.swift" \
        "$root/Sources/TarwinLoader/RelativeRelocations.swift" \
        "$root/Sources/TarwinLoader/ImportBindings.swift" \
        "$root/Sources/TarwinLoader/ArmImportBindings.swift" \
        "$root/Sources/TarwinLoader/RuntimeBindings.swift" \
        "$root/Sources/TarwinLoader/ArmRuntimeBindings.swift" \
        "$root/Sources/TarwinLoader/DispatchSelection.swift" \
        "$root/Sources/TarwinLoader/TLSOffsets.swift" \
        "$root/Sources/TarwinLoader/FeatureInitialization.swift" \
        "$root/Sources/TarwinLoader/RelocationWriteSet.swift" \
        "$root/Sources/TarwinLoader/ImageLoadCursor.swift" \
        "$root/Sources/TarwinLoader/ImportSlots.swift" \
        "$root/Sources/TarwinLoader/ImageInstallation.swift" \
        "$root/Sources/TarwinLoader/ImagePlacement.swift" \
        "$root/Sources/TarwinLoader/ImageTLSReservation.swift" \
        "$root/Sources/TarwinLoader/StaticTLSLayout.swift" \
        "$root/Sources/TarwinLoader/TLSTemplate.swift" \
        "$root/Sources/TarwinLoader/LoadedTLSTemplate.swift" \
        "$root/Sources/TarwinLoader/LateTLSInitialization.swift" \
        "$root/Sources/TarwinLoader/ImageSharing.swift" \
        "$root/Sources/TarwinLoader/ImageSharingCache.swift" \
        "$root/Sources/TarwinLoader/ImageRelroCursor.swift" \
        "$root/Sources/TarwinLoader/ImageRelroSealPlan.swift" \
        "$root/Sources/TarwinLoader/ImageFinalProtection.swift" \
        "$root/Sources/TarwinLoader/ImageLoadProtectionPlan.swift" \
        "$root/Sources/TarwinLoader/ImageLoadRegistration.swift" \
        "$root/Sources/TarwinLoader/PlainImageBindingInstallation.swift" \
        "$root/Sources/TarwinLoader/ArmImageBindingInstallation.swift" \
        "$root/Sources/TarwinLoader/TrainAdmission.swift" \
        "$root/Sources/TarwinLoader/BaselineFeatureSet.swift" \
        "$root/Sources/TarwinLoader/SVecAdmission.swift" \
        "$root/Sources/TarwinLoader/TargetClosure.swift" \
        "$root/Sources/TarwinLoader/EntitlementPolicy.swift" \
        "$root/Sources/TarwinLoader/RIDLIdentity.swift" \
        "$root/Sources/TarwinLoader/W0Baseline.swift" \
        "$root/Sources/TarwinLoader/UnsignedArtifact.swift" \
        "$root/Sources/TarwinLoader/HybridEnvelope.swift" \
        "$root/Sources/TarwinLoader/TargetSupport.swift" \
        "$root/Sources/TarwinLoader/SignerAdmission.swift" \
        -o "$out/loader-core-$target.o"
    echo "Compiled loader core: $target"
done

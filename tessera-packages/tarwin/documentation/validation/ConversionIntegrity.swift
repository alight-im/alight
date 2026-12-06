import DocKit

/// Conversion contract and source-pair provenance for Tarwin's validation
/// and package-owned operator documentation.
///
/// This page is conversion metadata rather than implementation evidence. It
/// records the exact transformation invariant used for the operator-guide
/// conversions so later source edits can be propagated without accidentally
/// weakening an operational contract into a summary.
@DocPage(title: "Tarwin operator-guide conversion integrity", path: "tarwin/validation/conversion-integrity")
enum OperatorGuideConversionIntegrity {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Purpose").docHeading(1).tocID("purpose")

        DocText(#"""
        Tarwin's validation and operator documents are operational contracts: they name exact harness behavior, evidence boundaries, machine-readable formats, trust decisions and failure semantics. Their DocKit conversion is therefore auditable rather than editorial. A reader must be able to tell which page carries each markdown source, what representation the markdown structure received and which invariants a later edit must preserve. This page records that contract for the central validation shard, the end-to-end boot-validation contract, the package-owned boot, platform, image, update and panic-recovery operator contracts, the release-packaging contract and the package-owned validation probes and hosted harnesses.
        """#)

        DocText(#"""
        The page adds no implementation evidence and does not relax the release-blocked status of Tarwin. It also does not by itself authorise deletion of the markdown originals: their removal is a separate tree-wide migration outside the validation and package-owned documentation shards.
        """#)

        DocText("Transformation contract").docHeading(1).tocID("transformation-contract")

        DocText(#"""
        Each converted source follows the same line-preserving transformation. The first markdown heading becomes the DocKit page title. Every lower-level markdown heading outside a fenced code block becomes a typed DocKit heading with a stable table-of-contents anchor. Heading depth is preserved relative to that page title in DocKit's section numbering: a source level-two heading is `docHeading(1)`, a source level-three heading is `docHeading(2)`, and so on. Every remaining nonblank source line is carried in the same order inside the page's `DocMarkdown` blocks, exactly as written, including tables, inline links, command blocks, bullets, indentation, version strings, evidence caveats and limitation statements. The source sequence is contiguous within the page: conversion or integration prose may follow the complete conversion, never interleave with it. Blank lines are markdown spacing rather than content; the audit compares the ordered nonblank lines.
        """#)

        DocText(#"""
        A `#` line inside a fenced command block is a shell or configuration comment, not a markdown heading. This distinction matters in the firmware probe operator guide, whose trusted-enrollment pin instructions begin with `#` inside a shell example. Treating those lines as headings would remove source content from the line-preservation check and miscount the page's real headings.
        """#)

        DocText(#"""
        Conversion notes and integration prose may be additive, but they must not replace source text. For `docs/README.md`, the converted source is contiguous at the start of `tarwin`; the conversion note follows only after the complete source text. In the exact operator conversion of `packaging/README.md`, the subsystem-oriented packaging pages landed by another lane are not treated as a reason to drop any line: `tarwin/release-packaging` remains the full-fidelity package-owned contract, while those pages provide additional navigation and subsystem context.
        """#)

        DocText("Current audit result").docHeading(1).tocID("current-audit-result")

        DocText(#"""
        At this ledger revision the operator conversion set contains thirty-nine source/page pairs carrying 6,360 ordered nonheading content lines, thirty-nine first headings represented exactly as page titles and eighty-nine typed lower-level headings. Every pair satisfies the transformation contract above. The conformance acceptance page carries the current `tarwin-performance-health` version-2 contract, including positional rows, execution identity uniqueness, reference-ISA logical-CPU population evidence and the `unique-execution-required` performance definition rows exactly as the source specifies.
        """#)

        DocText(#"""
        These counts are audit facts rather than caps. When a source gains or loses a line or heading, the source edit and the DocKit conversion move in the same request and this map moves with them. A source that no longer satisfies the line-preserving invariant is not converted for the purposes of the central ledger, even if a page with similar subject matter exists.
        """#)

        DocText("End-to-end render gate").docHeading(1).tocID("end-to-end-render-gate")

        DocText(#"""
        At this ledger revision the strict DocKit extraction and render pipeline has processed the complete `tessera-packages/tarwin/documentation` tree end-to-end: 3,417 page units, including every converted operator page and every decision-row page, rendered with zero diagnostics. The pipeline precondition for retiring markdown originals is therefore no longer blocked by these conversions. The originals still remain in the tree because deleting them is a coordinated migration across package ownership boundaries, not because any line in this conversion set is missing or because the render pipeline rejects the tree.
        """#)

        DocText("Source-pair map").docHeading(1).tocID("source-pair-map")

        DocText(#"""
        `docs/README.md` — 32 carried lines, 1 typed heading, page `tarwin`, `TarwinDocumentationIndex.swift`.
        """#)

        DocText(#"""
        `docs/validation.md` — 658 carried lines, 13 typed headings, page `tarwin/validation`, `validation/ValidationGuide.swift`.
        """#)

        DocText(#"""
        `conformance/README.md` — 382 carried lines, 8 typed headings, page `tarwin/validation/acceptance`, `validation/AcceptanceConformance.swift`.
        """#)

        DocText(#"""
        `conformance/fuzz/README.md` — 84 carried lines, 3 typed headings, page `tarwin/validation/malformed-input-harnesses`, `validation/MalformedInputHarnesses.swift`.
        """#)

        DocText(#"""
        `conformance/guest/README.md` — 725 carried lines, 4 typed headings, page `tarwin/validation/conformance-guest`, `validation/ConformanceGuest.swift`.
        """#)

        DocText(#"""
        `conformance/hosted-e2e/README.md` — 83 carried lines, 1 typed heading, page `tarwin/validation/hosted-io-acceptance`, `validation/HostedIOAcceptance.swift`.
        """#)

        DocText(#"""
        `conformance/scale/README.md` — 35 carried lines, page `tarwin/validation/massive-scale-conformance`, `validation/MassiveScaleConformance.swift`.
        """#)

        DocText(#"""
        `conformance/tarwind-hosted/README.md` — 29 carried lines, page `tarwin/validation/hosted-composition-checks`, `validation/HostedCompositionChecks.swift`.
        """#)

        DocText(#"""
        `tarwin-arch-hosted/conformance/README.md` — 156 carried lines, page `tarwin/validation/hosted-conformance-execution`, `validation/HostedConformanceExecution.swift`.
        """#)

        DocText(#"""
        `conformance/e2e/README.md` — 525 carried lines, 5 typed headings, page `tarwin/boot/end-to-end-validation`, `package-owned/EndToEndBootValidation.swift`.
        """#)

        DocText(#"""
        `packaging/README.md` — 897 carried lines, 23 typed headings, page `tarwin/release-packaging`, `package-owned/ReleasePackaging.swift`.
        """#)

        DocText(#"""
        `tarboot/soc/README.md` — 88 carried lines, page `tarwin/boot/soc-chain-operator-contract`, `package-owned/SoCChainOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarboot/uefi/README.md` — 178 carried lines, page `tarwin/boot/uefi-chain-operator-contract`, `package-owned/UEFIChainOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-update/README.md` — 90 carried lines, page `tarwin/update/operator-contract`, `package-owned/UpdateOperatorContract.swift`.
        """#)

        DocText(#"""
        `kcore/PLATFORM.md` — 86 carried lines, 3 typed headings, page `tarwin/validation/platform-implementation-status`, `package-owned/PlatformImplementationStatus.swift`.
        """#)

        DocText(#"""
        `tarwin-image/README.md` — 22 carried lines, page `tarwin/image/operator-contract`, `package-owned/ImageOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-panic/README.md` — 528 carried lines, 6 typed headings, page `tarwin/panic/operator-contract`, `package-owned/PanicRecoveryOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/virtio/tests/GuestController/README.md` — 69 carried lines, 2 typed headings, page `tarwin/validation/virtio-guest-controller`, `package-owned/VirtioGuestControllerValidation.swift`.
        """#)

        DocText(#"""
        `tarboot/tests/AArch64TransferProbe/README.md` — 22 carried lines, page `tarwin/validation/aarch64-transfer-probe`, `package-owned/AArch64TransferProbeValidation.swift`.
        """#)

        DocText(#"""
        `tarboot/tests/FirmwareProbe/README.md` — 384 carried lines, 9 typed headings, page `tarwin/validation/uefi-firmware-interop`, `package-owned/FirmwareProbeValidation.swift`.
        """#)

        DocText(#"""
        `tarboot/tests/RV64TransferProbe/README.md` — 28 carried lines, page `tarwin/validation/rv64-transfer-probe`, `package-owned/RV64TransferProbeValidation.swift`.
        """#)

        DocText(#"""
        `tarboot/tests/VHEProbe/README.md` — 109 carried lines, 1 typed heading, page `tarwin/validation/vhe-host-exception-probe`, `package-owned/VHEProbeValidation.swift`.
        """#)

        DocText(#"""
        `tarboot/tests/X64TransferProbe/README.md` — 19 carried lines, page `tarwin/validation/x64-transfer-probe`, `package-owned/X64TransferProbeValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-block/hosted/tarwin-block-hosted/README.md` — 131 carried lines, page `tarwin/validation/hosted-block-device`, `package-owned/HostedBlockDeviceValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-hv/tests/ArmStageTwoProbe/README.md` — 26 carried lines, page `tarwin/validation/aarch64-stage-two-execution`, `package-owned/ArmStageTwoProbeValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-hv/tests/StageTwoHarness/README.md` — 103 carried lines, 2 typed headings, page `tarwin/validation/stage-two-translation-diagnostics`, `package-owned/StageTwoHarnessValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-hv/tests/VMXMachine/README.md` — 29 carried lines, page `tarwin/validation/vmx-machine-monitor`, `package-owned/VMXMachineValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-loader/hosted/README.md` — 109 carried lines, 2 typed headings, page `tarwin/validation/hosted-image-loading`, `package-owned/HostedImageLoadingValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-loader/tests/LoaderExecutionProbe/README.md` — 83 carried lines, 2 typed headings, page `tarwin/validation/loader-execution-probe`, `package-owned/LoaderExecutionProbeValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-mm/hosted/README.md` — 44 carried lines, page `tarwin/validation/hosted-memory`, `package-owned/HostedTarwinMemoryValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-net/hosted/tarwin-net-hosted/README.md` — 41 carried lines, page `tarwin/validation/hosted-network-endpoints`, `package-owned/HostedNetworkValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-probe/tests/NativeHitProbe/README.md` — 24 carried lines, page `tarwin/validation/native-hit-probe`, `package-owned/NativeHitProbeValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-security/tests/SecurityExecutionProbe/README.md` — 81 carried lines, 2 typed headings, page `tarwin/validation/security-execution-probe`, `package-owned/SecurityExecutionProbeValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-security/tests/SpeculationExecutionProbe/README.md` — 73 carried lines, 2 typed headings, page `tarwin/validation/speculation-execution-probe`, `package-owned/SpeculationExecutionProbeValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-syscall/hosted/README.md` — 65 carried lines, page `tarwin/validation/hosted-gate-protocol`, `package-owned/HostedGateProtocolValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-syscall/tests/ExecutionProbe/README.md` — 61 carried lines, page `tarwin/validation/execution-code-firmware-guest`, `package-owned/ExecutionProbeValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-syscall/tests/UserTrapProbe/README.md` — 64 carried lines, page `tarwin/validation/user-trap-probe`, `package-owned/UserTrapProbeValidation.swift`.
        """#)

        DocText(#"""
        `trfs/hosted/trfs-hosted/README.md` — 170 carried lines, page `tarwin/validation/hosted-trfs-mount-shared-folders`, `package-owned/HostedTRFSValidation.swift`.
        """#)

        DocText(#"""
        `trfs/tests/GuestIO/README.md` — 27 carried lines, page `tarwin/validation/debug-guest-storage-check`, `package-owned/GuestIOValidation.swift`.
        """#)

        DocText("Maintenance rule").docHeading(1).tocID("maintenance-rule")

        DocText(#"""
        Every future edit to one of these markdown sources is incomplete until the owning DocKit page and the central conversion ledger change in the same request. When another documentation lane lands a page that overlaps one of these contracts, the lane index may link that page as navigation, but the source remains unreconciled unless the landed page or pages satisfy this exact transformation contract. Conversely, once the invariant is proved, the central ledger must name the exact page or pages rather than leaving the source in the unreconciled package-owned inventory.
        """#)
    }
}

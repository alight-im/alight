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
        Tarwin's validation and operator documents are operational contracts: they name exact harness behavior, evidence boundaries, machine-readable formats, trust decisions and failure semantics. Their DocKit conversion is therefore auditable rather than editorial. A reader must be able to tell which page carries each markdown source, what representation the markdown structure received and which invariants a later edit must preserve. This page records that contract for the central validation shard, the end-to-end boot-validation contract, the package-owned boot, platform, image, update and panic-recovery operator contracts, the release-packaging contract, the package-owned validation probes, hosted harnesses, disposable QEMU signing fixture and networking adversarial audit, the remaining package-owned operator README contracts across the driver, LibTessera, hosted layer-zero, block, device, GPU, IPC, loader, networking, power, security, task and TRFS packages, and the package-owned architecture, wire-format, change-history and decision-source markdown contracts converted into the package-owned documentation shard.
        """#)

        DocText(#"""
        The page adds no implementation evidence and does not relax the release-blocked status of Tarwin. It also does not by itself authorise deletion of the markdown originals: their removal is a separate tree-wide migration outside the validation and package-owned documentation shards.
        """#)

        DocText("Transformation contract").docHeading(1).tocID("transformation-contract")

        DocText(#"""
        Each converted source follows the same line-preserving transformation. The first markdown heading becomes the DocKit page title. Every lower-level markdown heading outside a fenced code block becomes a typed DocKit heading with a stable table-of-contents anchor. That anchor is not editorial: it is exactly DocKit's deterministic `DocSlug.make` rendering of the heading text, so a converted heading cannot drift away from the anchor operators already use while remaining inside the conversion contract. Heading depth is preserved relative to that page title in DocKit's section numbering: a source level-two heading is `docHeading(1)`, a source level-three heading is `docHeading(2)`, and so on. Every remaining nonblank source line is carried in the same order inside the page's `DocMarkdown` blocks, exactly as written, including tables, inline links, command blocks, bullets, indentation, version strings, evidence caveats and limitation statements. The source sequence is contiguous within the page: conversion or integration prose may follow the complete conversion, never interleave with it. Additive raw `DocMarkdown` prose after that complete conversion must begin behind a typed DocKit heading rather than continuing the source stream directly, so a stale source row cannot masquerade as carried content. Blank lines are markdown spacing rather than content; the audit compares the ordered nonblank lines.
        """#)

        DocText(#"""
        A `#` line inside a fenced command block is a shell or configuration comment, not a markdown heading. This distinction matters in the firmware probe operator guide, whose trusted-enrollment pin instructions begin with `#` inside a shell example. Treating those lines as headings would remove source content from the line-preservation check and miscount the page's real headings.
        """#)

        DocText(#"""
        Conversion notes and integration prose may be additive, but they must not replace source text. For `docs/README.md`, the converted source is contiguous at the start of `tarwin`; the conversion note follows only after the complete source text. In the exact operator conversion of `packaging/README.md`, the subsystem-oriented packaging pages landed by another lane are not treated as a reason to drop any line: `tarwin/release-packaging` remains the full-fidelity package-owned contract, while those pages provide additional navigation and subsystem context.
        """#)

        DocText("Current audit result").docHeading(1).tocID("current-audit-result")

        DocText(#"""
        At this ledger revision the operator conversion set contains 119 source/page pairs carrying 21,404 ordered nonheading content lines, 119 exact first-heading page titles and 371 typed lower-level headings. Every pair satisfies the transformation contract above. The conformance acceptance page carries the current `tarwin-performance-health` version-3 contract, including positional rows, execution identity uniqueness, sealed machine logical-processor population cross-checks and the `machine-processors-cross-bound` performance definition rows exactly as the source specifies.
        """#)

        DocText(#"""
        These counts are audit facts rather than caps. When a source gains or loses a line or heading, the source edit and the DocKit conversion move in the same request and this map moves with them. A source that no longer satisfies the line-preserving invariant is not converted for the purposes of the central ledger, even if a page with similar subject matter exists.
        """#)

        DocText("End-to-end render gate").docHeading(1).tocID("end-to-end-render-gate")

        DocText(#"""
        At this ledger revision the strict DocKit extraction and render pipeline has not processed the complete page content of `tessera-packages/tarwin/documentation` end-to-end: 3,636 page units are the audited input inventory, including every converted operator page and every decision-row page, but strict extraction rejects the foreign malformed `@DocPage` annotation in `tarwin-task/LifecycleUserExceptionProjectionDoc.swift` with missing title, path and content-builder diagnostics. The pipeline precondition for retiring markdown originals therefore remains blocked by that foreign page, not by these conversions. The originals still remain in the tree because deleting them is prohibited until the strict pipeline renders the converted tree end-to-end. The render input is the documentation tree's page content: the `verification` directories beside the shards hold executable audit host tooling rather than documentation and are not page input, which the executable audit now enforces by rejecting unannotated swift sources everywhere else in the tree.
        """#)

        DocText(#"""
        Repeat the render gate from the Tessera repository root with the queued Swift toolchain. The first command compiles the compiler; the copy step selects exactly the documentation page tree while excluding `verification` host-tool packages, which are executable audit tooling rather than page input. Both scratch directories are ignored build output, not documentation source:
        """#)

        DocCode(#"""
        swift build --package-path swift-packages/dokit --product dockit
        rm -rf .tessera-build/dokit/tarwin-documentation-pages \
          .tessera-build/dokit/tarwin-documentation
        mkdir -p .tessera-build/dokit/tarwin-documentation-pages
        rsync -a --exclude 'verification/' \
          tessera-packages/tarwin/documentation/ \
          .tessera-build/dokit/tarwin-documentation-pages/
        swift-packages/dokit/.build/debug/dockit build \
          --pages .tessera-build/dokit/tarwin-documentation-pages \
          --output .tessera-build/dokit/tarwin-documentation \
          --base-url /docs \
          --strict --verbose
        """#, language: "sh")

        DocText("Executable verification").docHeading(1).tocID("executable-verification")

        DocText(#"""
        The audit is executable, not only a prose claim. The Swift package in `validation/verification` builds the `verify-tarwin-documentation-index` host tool. Run it from that package directory with `swift run verify-tarwin-documentation-index` or pass any checkout's Tarwin root with `--tarwin-root <path-to-tessera-packages/tarwin>`; the tool otherwise discovers the root by walking upward from the invocation directory and contains no machine-specific path.
        """#)

        DocText(#"""
        The same package builds `convert-tarwin-operator-page`, the Swift conversion tool for one strict source/page pair. Given `--source <markdown-file>` and `--page <dokit-swift-page>` it rewrites that page's converted source body with the line-preserving transformation above, renewing the page title from the source's first heading and failing closed when the source has content before that heading, repeats a level-one heading or carries the raw-string delimiter or source-end-marker shapes the representation cannot hold. The emitted body carries the invisible `tarwin-operator-conversion-source-end` comment after the strict source stream; later conversion runs preserve additive integration material after that boundary, so repairing a source cannot silently discard the central catalogue or another page's integration material. An unmarked page with detectable additive content is refused rather than rewritten destructively. The tool is deliberately one-pair and explicit rather than tree-wide: a source edit, its regenerated page and the moved counts below remain one reviewable conversion request. Its `--benchmark` mode reports elapsed milliseconds with source-line and emitted-byte dimensions for that conversion operation rather than embedding a machine-specific time budget.
        """#)

        DocText(#"""
        The same package builds `repair-tarwin-operator-conversions`, the batch repair driver for source drift originating outside this lane. Package-owned markdown sources are edited by the lanes owning those packages, so a source can move in a landed request without its conversion moving; repairing that drift by hand across the whole strict map is a recurring transcription cost rather than a one-time migration. The driver re-emits every strict pair whose page is not already byte-exact emitter output through the same audited one-pair transformation, moves each drifted pair's per-source carried-line and typed-heading counts and the aggregate counts in this page and the central index to the recomputed values, and reports rather than touches any pair the transformation refuses, so a repair run never partially rewrites content the audit pins. It performs no catalogue or render-count integration: those counts move only when the documentation tree gains or loses pages, which the central lane integrates separately. Its `--benchmark` mode reports elapsed milliseconds with rewritten-page and recounted-pair dimensions for the repair operation.
        """#)

        DocText(#"""
        `--benchmark` keeps the audit itself unchanged and additionally prints one machine-readable operation measurement after the complete scan: elapsed milliseconds together with the audited page-unit, markdown-source, strict-pair and carried-line counts. That is the operation-level performance evidence for this host tool at the real tree scale; it deliberately records dimensions rather than a machine-specific pass or fail time budget.
        """#)

        DocText(#"""
        `--emit-integration` keeps the audit itself unchanged and additionally prints the mechanical catalogue-integration material for the current tree: one ready-to-paste `DocLink` row in exactly the audited spelling for every landed page not yet catalogued in the central index, built from the page's own `@DocPage` title, visible DocKit path and source-file provenance rather than hand-copied, plus a line naming every stale catalogue row whose page file is absent and the correct documented non-decision, decision-root, decision-gateway, decision-row and page-unit counts with the additive decision-shard counts. Integrating a page another documentation lane landed is then a paste of verified rows and a count move in the same request rather than a manual transcription that can drift; a page with a malformed annotation is excluded from emission because it must be repaired before it can be catalogued.
        """#)

        DocText(#"""
        The verifier parses the source-pair map below, reconstructs every markdown source as an ordered stream of typed headings and nonblank content lines, reconstructs every DocKit page in the same event form and requires the complete source stream to be the exact prefix of the page stream. It checks each first heading against the `@DocPage` title, each ledger path against the annotation path, every per-source carried-line and typed-heading count, and the aggregate counts in this page and the central index. Every converted typed heading must carry a `.tocID`, and that identifier must equal the same deterministic Unicode letter-and-number slug derivation DocKit's `DocSlug.make` uses; a missing, manual or drifting anchor is a conversion failure rather than harmless presentation metadata. Once the complete source stream has matched, it rejects visible additive prose or structural nodes positioned before the end of that source stream, because conversion and integration prose may follow the complete conversion but never split it. Additive material after that stream must be protected by the `tarwin-operator-conversion-source-end` boundary, so mechanical conversion can preserve it. It also rejects raw `DocMarkdown` lines that continue without an additive typed DocKit heading, because such lines are indistinguishable from stale source content. It also scans the Tarwin tree for markdown documents missing from the central conversion ledger, recognising `.md` and `.markdown` extensions case-insensitively and treating CR, LF and CRLF line endings as line structure rather than payload, then checks the ledger's converted, in-progress and pending state counts and rejects duplicate or unrecognized state entries. Strict source-pair entries must be marked converted; converted sources outside the strict map, currently the multi-page coverage and decision ledgers, must be named by a conversion-integrity page owning their shard-specific contract. Finally it checks that every landed non-decision DocKit page and every decision root or gateway page is catalogued in `TarwinDocumentationIndex.swift`, requires each individual catalogue row to be navigable to the page it names, to keep its typed destination equal to its visible DocKit path and to name exactly the title and DocKit path in that file's `@DocPage` annotation, rejects malformed page annotations, misplaced decision-shard pages and duplicate DocKit page paths across the tree, and compares the root decision-ledger, gateway and additive decision-row shard counts and the rendered page-unit counts recorded in both ledgers with the files present in the documentation tree. It never counts files under a `verification` directory carrying a `Package.swift` host-tool manifest as documentation pages, because those directories hold executable audit tooling rather than documentation content, even when their source text spells the attribute inside strings or comments. A directory named `verification` without that package boundary is itself an audit failure rather than a hiding place for unmanaged sources. The verifier rejects every swift source elsewhere in the documentation tree that carries no `@DocPage` annotation at all: such a file is invisible to the page inventory while still reaching the strict render extraction input, so it is unmanaged drift rather than a page.
        """#)

        DocText(#"""
        A failure means the conversion or central index is not merely imprecise but out of contract: either source content has been dropped or reordered, a count is stale, a converted heading anchor is missing or no longer the deterministic DocKit slug, a markdown document is untracked, a conversion state or page reference disagrees with the source-pair map, a multi-page conversion has no owning integrity contract, additive raw markdown continues without a typed heading after the source is complete, additive material lacks its mechanical-preservation boundary, or another documentation lane has landed a page without integrating it in the central catalogue. Additional DocKit prose after a complete converted source remains allowed when raw markdown additive material is introduced behind a typed heading; additive material before or inside the source stream is not.
        """#)

        DocText("Source-pair map").docHeading(1).tocID("source-pair-map")

        DocText(#"""
        `docs/README.md` — 32 carried lines, 1 typed heading, page `tarwin`, `TarwinDocumentationIndex.swift`.
        """#)

        DocText(#"""
        `docs/validation.md` — 658 carried lines, 13 typed headings, page `tarwin/validation`, `validation/ValidationGuide.swift`.
        """#)

        DocText(#"""
        `conformance/README.md` — 402 carried lines, 8 typed headings, page `tarwin/validation/acceptance`, `validation/AcceptanceConformance.swift`.
        """#)

        DocText(#"""
        `conformance/fuzz/README.md` — 84 carried lines, 3 typed headings, page `tarwin/validation/malformed-input-harnesses`, `validation/MalformedInputHarnesses.swift`.
        """#)

        DocText(#"""
        `conformance/guest/README.md` — 735 carried lines, 4 typed headings, page `tarwin/validation/conformance-guest`, `validation/ConformanceGuest.swift`.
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
        `tarwin-arch-hosted/conformance/README.md` — 199 carried lines, page `tarwin/validation/hosted-conformance-execution`, `validation/HostedConformanceExecution.swift`.
        """#)

        DocText(#"""
        `conformance/e2e/README.md` — 525 carried lines, 5 typed headings, page `tarwin/boot/end-to-end-validation`, `package-owned/EndToEndBootValidation.swift`.
        """#)

        DocText(#"""
        `packaging/README.md` — 1265 carried lines, 25 typed headings, page `tarwin/release-packaging`, `package-owned/ReleasePackaging.swift`.
        """#)

        DocText(#"""
        `tarboot/soc/README.md` — 88 carried lines, page `tarwin/boot/soc-chain-operator-contract`, `package-owned/SoCChainOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarboot/uefi/README.md` — 178 carried lines, page `tarwin/boot/uefi-chain-operator-contract`, `package-owned/UEFIChainOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-update/README.md` — 112 carried lines, page `tarwin/update/operator-contract`, `package-owned/UpdateOperatorContract.swift`.
        """#)

        DocText(#"""
        `kcore/PLATFORM.md` — 86 carried lines, 3 typed headings, page `tarwin/validation/platform-implementation-status`, `package-owned/PlatformImplementationStatus.swift`.
        """#)

        DocText(#"""
        `tarwin-image/README.md` — 27 carried lines, page `tarwin/image/operator-contract`, `package-owned/ImageOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-panic/README.md` — 605 carried lines, 6 typed headings, page `tarwin/panic/operator-contract`, `package-owned/PanicRecoveryOperatorContract.swift`.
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
        `tarwin-block/hosted/tarwin-block-hosted/README.md` — 190 carried lines, page `tarwin/validation/hosted-block-device`, `package-owned/HostedBlockDeviceValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-hv/tests/ArmStageTwoProbe/README.md` — 26 carried lines, page `tarwin/validation/aarch64-stage-two-execution`, `package-owned/ArmStageTwoProbeValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-hv/tests/StageTwoHarness/README.md` — 103 carried lines, 2 typed headings, page `tarwin/validation/stage-two-translation-diagnostics`, `package-owned/StageTwoHarnessValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-hv/tests/VMXMachine/README.md` — 35 carried lines, page `tarwin/validation/vmx-machine-monitor`, `package-owned/VMXMachineValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-loader/hosted/README.md` — 109 carried lines, 2 typed headings, page `tarwin/validation/hosted-image-loading`, `package-owned/HostedImageLoadingValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-loader/tests/LoaderExecutionProbe/README.md` — 83 carried lines, 2 typed headings, page `tarwin/validation/loader-execution-probe`, `package-owned/LoaderExecutionProbeValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-loader/SIGN-FIXTURE.md` — 45 carried lines, page `tarwin/validation/qemu-signing-fixture`, `package-owned/SignFixtureValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-mm/hosted/README.md` — 44 carried lines, page `tarwin/validation/hosted-memory`, `package-owned/HostedTarwinMemoryValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-net/hosted/tarwin-net-hosted/README.md` — 41 carried lines, page `tarwin/validation/hosted-network-endpoints`, `package-owned/HostedNetworkValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-net/AUDIT.md` — 896 carried lines, 9 typed headings, page `tarwin/validation/net-adversarial-audit`, `package-owned/TarwinNetAuditValidation.swift`.
        """#)

        DocText(#"""
        `tarwin-probe/tests/NativeHitProbe/README.md` — 35 carried lines, page `tarwin/validation/native-hit-probe`, `package-owned/NativeHitProbeValidation.swift`.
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

        DocText(#"""
        `drivers/acpi-ec/README.md` — 96 carried lines, 3 typed headings, page `tarwin/drivers/acpi-ec/operator-contract`, `package-owned/TarwinDriversAcpiEcOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/acpi-power/README.md` — 54 carried lines, 1 typed heading, page `tarwin/drivers/acpi-power/operator-contract`, `package-owned/TarwinDriversAcpiPowerOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/acpi-thermal/README.md` — 74 carried lines, 1 typed heading, page `tarwin/drivers/acpi-thermal/operator-contract`, `package-owned/TarwinDriversAcpiThermalOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/adreno-gpu/README.md` — 55 carried lines, 1 typed heading, page `tarwin/drivers/adreno-gpu/operator-contract`, `package-owned/TarwinDriversAdrenoGpuOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/gpio/README.md` — 75 carried lines, 2 typed headings, page `tarwin/drivers/gpio/operator-contract`, `package-owned/TarwinDriversGpioOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/hid-sensors/README.md` — 73 carried lines, 2 typed headings, page `tarwin/drivers/hid-sensors/operator-contract`, `package-owned/TarwinDriversHidSensorsOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/i2c-designware/README.md` — 62 carried lines, page `tarwin/drivers/i2c-designware/operator-contract`, `package-owned/TarwinDriversI2cDesignwareOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/i2c-hid/README.md` — 65 carried lines, page `tarwin/drivers/i2c-hid/operator-contract`, `package-owned/TarwinDriversI2cHidOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/input/README.md` — 38 carried lines, page `tarwin/drivers/input/operator-contract`, `package-owned/TarwinDriversInputOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/mac-audio/README.md` — 214 carried lines, 5 typed headings, page `tarwin/drivers/mac-audio/operator-contract`, `package-owned/TarwinDriversMacAudioOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/mac-display/README.md` — 165 carried lines, 4 typed headings, page `tarwin/drivers/mac-display/operator-contract`, `package-owned/TarwinDriversMacDisplayOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/mac-hid/README.md` — 251 carried lines, 5 typed headings, page `tarwin/drivers/mac-hid/operator-contract`, `package-owned/TarwinDriversMacHidOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/mac-power/README.md` — 128 carried lines, 2 typed headings, page `tarwin/drivers/mac-power/operator-contract`, `package-owned/TarwinDriversMacPowerOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/metal-gpu/README.md` — 70 carried lines, page `tarwin/drivers/metal-gpu/operator-contract`, `package-owned/TarwinDriversMetalGpuOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/nvme/README.md` — 128 carried lines, page `tarwin/drivers/nvme/operator-contract`, `package-owned/TarwinDriversNvmeOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/pinctrl/README.md` — 58 carried lines, 2 typed headings, page `tarwin/drivers/pinctrl/operator-contract`, `package-owned/TarwinDriversPinctrlOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/platform/README.md` — 229 carried lines, 5 typed headings, page `tarwin/drivers/platform/operator-contract`, `package-owned/TarwinDriversPlatformOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/ps2/README.md` — 145 carried lines, 1 typed heading, page `tarwin/drivers/ps2/operator-contract`, `package-owned/TarwinDriversPs2OperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/rtc/README.md` — 85 carried lines, 2 typed headings, page `tarwin/drivers/rtc/operator-contract`, `package-owned/TarwinDriversRtcOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/scmi/README.md` — 102 carried lines, 2 typed headings, page `tarwin/drivers/scmi/operator-contract`, `package-owned/TarwinDriversScmiOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/tvgpu/README.md` — 20 carried lines, page `tarwin/drivers/tvgpu/operator-contract`, `package-owned/TarwinDriversTvgpuOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/ufs/README.md` — 118 carried lines, page `tarwin/drivers/ufs/operator-contract`, `package-owned/TarwinDriversUfsOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/usb-audio/README.md` — 65 carried lines, 2 typed headings, page `tarwin/drivers/usb-audio/operator-contract`, `package-owned/TarwinDriversUsbAudioOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/usb-bluetooth/README.md` — 81 carried lines, 3 typed headings, page `tarwin/drivers/usb-bluetooth/operator-contract`, `package-owned/TarwinDriversUsbBluetoothOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/usb-ccid/README.md` — 101 carried lines, 4 typed headings, page `tarwin/drivers/usb-ccid/operator-contract`, `package-owned/TarwinDriversUsbCcidOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/usb-dfu/README.md` — 46 carried lines, 4 typed headings, page `tarwin/drivers/usb-dfu/operator-contract`, `package-owned/TarwinDriversUsbDfuOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/usb-net/README.md` — 74 carried lines, 2 typed headings, page `tarwin/drivers/usb-net/operator-contract`, `package-owned/TarwinDriversUsbNetOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/usb-printer/README.md` — 58 carried lines, 2 typed headings, page `tarwin/drivers/usb-printer/operator-contract`, `package-owned/TarwinDriversUsbPrinterOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/usb-serial/README.md` — 110 carried lines, 2 typed headings, page `tarwin/drivers/usb-serial/operator-contract`, `package-owned/TarwinDriversUsbSerialOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/usb-storage/README.md` — 192 carried lines, page `tarwin/drivers/usb-storage/operator-contract`, `package-owned/TarwinDriversUsbStorageOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/usb-typec/README.md` — 51 carried lines, 1 typed heading, page `tarwin/drivers/usb-typec/operator-contract`, `package-owned/TarwinDriversUsbTypecOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/usb-video/README.md` — 81 carried lines, 2 typed headings, page `tarwin/drivers/usb-video/operator-contract`, `package-owned/TarwinDriversUsbVideoOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/usb/README.md` — 299 carried lines, 8 typed headings, page `tarwin/drivers/usb/operator-contract`, `package-owned/TarwinDriversUsbOperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/usb4/README.md` — 147 carried lines, 3 typed headings, page `tarwin/drivers/usb4/operator-contract`, `package-owned/TarwinDriversUsb4OperatorContract.swift`.
        """#)

        DocText(#"""
        `drivers/virtio/README.md` — 177 carried lines, 8 typed headings, page `tarwin/drivers/virtio/operator-contract`, `package-owned/TarwinDriversVirtioOperatorContract.swift`.
        """#)

        DocText(#"""
        `libtessera/README.md` — 495 carried lines, 4 typed headings, page `tarwin/libtessera/operator-contract`, `package-owned/TarwinLibtesseraOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-arch-hosted/README.md` — 1241 carried lines, 2 typed headings, page `tarwin/arch-hosted/operator-contract`, `package-owned/TarwinArchHostedOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-block/README.md` — 186 carried lines, 7 typed headings, page `tarwin/block/operator-contract`, `package-owned/TarwinBlockOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-block/kernel-ports/README.md` — 300 carried lines, 3 typed headings, page `tarwin/block/kernel-ports/operator-contract`, `package-owned/TarwinBlockKernelPortsOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-block/qos/README.md` — 116 carried lines, 2 typed headings, page `tarwin/block/qos/operator-contract`, `package-owned/TarwinBlockQosOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-block/qos/kernel/README.md` — 23 carried lines, page `tarwin/block/qos/kernel/operator-contract`, `package-owned/TarwinBlockQosKernelOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-block/qos/lifecycle-consumer/README.md` — 42 carried lines, 1 typed heading, page `tarwin/block/qos/lifecycle-consumer/operator-contract`, `package-owned/TarwinBlockQosLifecycleConsumerOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-device/README.md` — 502 carried lines, 25 typed headings, page `tarwin/device/operator-contract`, `package-owned/TarwinDeviceOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-device/device-memory/README.md` — 42 carried lines, 3 typed headings, page `tarwin/device/device-memory/operator-contract`, `package-owned/TarwinDeviceDeviceMemoryOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-device/restart-paths/README.md` — 75 carried lines, 6 typed headings, page `tarwin/device/restart-paths/operator-contract`, `package-owned/TarwinDeviceRestartPathsOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-device/restart/README.md` — 84 carried lines, page `tarwin/device/restart/operator-contract`, `package-owned/TarwinDeviceRestartOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-gpu/README.md` — 77 carried lines, page `tarwin/gpu/operator-contract`, `package-owned/TarwinGpuOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-gpu/kmetal-driver/README.md` — 621 carried lines, 20 typed headings, page `tarwin/gpu/kmetal-driver/operator-contract`, `package-owned/TarwinGpuKmetalDriverOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-ipc/README.md` — 662 carried lines, 20 typed headings, page `tarwin/ipc/operator-contract`, `package-owned/TarwinIpcOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-ipc/ring-memory/README.md` — 37 carried lines, page `tarwin/ipc/ring-memory/operator-contract`, `package-owned/TarwinIpcRingMemoryOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-loader/w0/README.md` — 159 carried lines, 1 typed heading, page `tarwin/loader/w0/operator-contract`, `package-owned/TarwinLoaderW0OperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-net/README.md` — 106 carried lines, 1 typed heading, page `tarwin/net/operator-contract`, `package-owned/TarwinNetOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-power/README.md` — 1323 carried lines, 18 typed headings, page `tarwin/power/operator-contract`, `package-owned/TarwinPowerOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-security/random/README.md` — 121 carried lines, page `tarwin/security/random/operator-contract`, `package-owned/TarwinSecurityRandomOperatorContract.swift`.
        """#)

        DocText(#"""
        `tarwin-task/README.md` — 106 carried lines, 1 typed heading, page `tarwin/task/operator-contract`, `package-owned/TarwinTaskOperatorContract.swift`.
        """#)

        DocText(#"""
        `trfs/README.md` — 191 carried lines, 20 typed headings, page `tarwin/trfs/operator-contract`, `package-owned/TarwinTrfsOperatorContract.swift`.
        """#)

        DocText(#"""
        `trfs/external-reference/README.md` — 122 carried lines, 5 typed headings, page `tarwin/trfs/external-reference/operator-contract`, `package-owned/TarwinTrfsExternalReferenceOperatorContract.swift`.
        """#)

        DocText(#"""
        `trfs/journal/README.md` — 52 carried lines, page `tarwin/trfs/journal/operator-contract`, `package-owned/TarwinTrfsJournalOperatorContract.swift`.
        """#)

        DocText("Architecture, wire-format and decision-source pairs").docHeading(2).tocID("architecture-wire-decision-source-pairs")

        DocText(#"""
        `TARWIN-CHANGES.md` — 375 carried lines, 1 typed heading, page `tarwin/changes`, `package-owned/TarwinChangeHistory.swift`.
        """#)

        DocText(#"""
        `tarwin-boot/decisions.md` — 91 carried lines, 14 typed headings, page `tarwin/boot/package-decision-proposals`, `package-owned/TarwinBootPackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        `tarwin-gpu/MosaicDisplay.md` — 254 carried lines, 9 typed headings, page `tarwin/gpu/mosaic-display-paravirtual-presentation`, `package-owned/MosaicDisplayParavirtualPresentation.swift`.
        """#)

        DocText(#"""
        `tarwin-loader/IMAGE-WIRE.md` — 60 carried lines, 7 typed headings, page `tarwin/loader/native-image-wire-source-contract`, `package-owned/NativeImageWireSourceContract.swift`.
        """#)

        DocText(#"""
        `tarwin-loader/INTEGRITY.md` — 17 carried lines, page `tarwin/loader/executable-page-integrity-source-contract`, `package-owned/ExecutablePageIntegritySourceContract.swift`.
        """#)

        DocText(#"""
        `tarwin-net/COMPOSITION.md` — 96 carried lines, 5 typed headings, page `tarwin/net/composition-layer-source-contract`, `package-owned/TarwinNetCompositionLayerSourceContract.swift`.
        """#)

        DocText(#"""
        `tarwin-net/WORKER.md` — 908 carried lines, 17 typed headings, page `tarwin/net/worker-composition-source-contract`, `package-owned/TarwinNetWorkerCompositionSourceContract.swift`.
        """#)

        DocText(#"""
        `tarwin-object/decisions.md` — 78 carried lines, page `tarwin/object/package-decision-proposals`, `package-owned/TarwinObjectPackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        `tarwin-panic/decisions.md` — 107 carried lines, page `tarwin/panic/package-decision-proposals`, `package-owned/TarwinPanicPackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        `tarwin-power/decisions.md` — 209 carried lines, page `tarwin/power/package-decision-proposals`, `package-owned/TarwinPowerPackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        `tarwin-probe/decisions.md` — 101 carried lines, page `tarwin/probe/package-decision-proposals`, `package-owned/TarwinProbePackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        `tarwin-security/decisions.md` — 65 carried lines, page `tarwin/security/package-decision-proposals`, `package-owned/TarwinSecurityPackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        `tarwin-sync/decisions.md` — 77 carried lines, page `tarwin/sync/package-decision-proposals`, `package-owned/TarwinSyncPackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        `tarwin-syscall/decisions.md` — 133 carried lines, page `tarwin/syscall/package-decision-proposals`, `package-owned/TarwinSyscallPackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        `tarwin-task/decisions.md` — 76 carried lines, page `tarwin/task/package-decision-proposals`, `package-owned/TarwinTaskPackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        `tarwin-time/decisions.md` — 76 carried lines, page `tarwin/time/package-decision-proposals`, `package-owned/TarwinTimePackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        `tarwin-trace/decisions.md` — 159 carried lines, page `tarwin/trace/package-decision-proposals`, `package-owned/TarwinTracePackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        `tarwin-update/decisions.md` — 125 carried lines, page `tarwin/update/package-decision-proposals`, `package-owned/TarwinUpdatePackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        `trfs/TRFS.md` — 1 carried line, page `tarwin/trfs/specification-source-contract`, `package-owned/TrfsSpecificationSourceContract.swift`.
        """#)

        DocText(#"""
        `tvmm/ANDROID.md` — 4 carried lines, page `tarwin/tvmm/android-window-bridge`, `package-owned/TvmmAndroidWindowBridge.swift`.
        """#)

        DocText("Maintenance rule").docHeading(1).tocID("maintenance-rule")

        DocText(#"""
        Every future edit to one of these markdown sources is incomplete until the owning DocKit page and the central conversion ledger change in the same request. When another documentation lane lands a page that overlaps one of these contracts, the lane index may link that page as navigation, but the source remains unreconciled unless the landed page or pages satisfy this exact transformation contract. Conversely, once the invariant is proved, the central ledger must name the exact page or pages rather than leaving the source in the unreconciled package-owned inventory.
        """#)
    }
}

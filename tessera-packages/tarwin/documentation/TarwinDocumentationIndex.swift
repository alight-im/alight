import DocKit

/// Root index of the Tarwin DocKit documentation tree and the ledger of the
/// markdown-to-DocKit conversion itself.
///
/// Every page under `tessera-packages/tarwin/documentation` is a `@DocPage`
/// Swift file, one file per page, sharded into one folder per subsystem so
/// parallel lanes produce disjoint Cairn merges. The strict DocKit pipeline
/// has rendered this tree's page content end-to-end, so the render gate no
/// longer blocks retirement of the original markdown; deletion is still a separate
/// tree-wide migration across package ownership boundaries. Until that
/// migration this index is the conversion-coverage tracker: each source
/// document is listed here with its conversion state, and the lane keeps
/// this ledger current in the same request as every conversion.
@DocPage(title: "Tarwin documentation", path: "tarwin")
enum TarwinDocumentationIndex {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        This directory is the documentation lane's canonical index for the Tarwin
        implementation. It separates three kinds of material that are easy to confuse:

        - [coverage.md](coverage.md) — the requirement-by-requirement evidence ledger.
          It records what exists, what the evidence does not prove and what remains
          before a requirement can be called implemented.
        - Implementation decisions are organized into typed subsystem guides. Entries
          record the exact mechanism chosen where the specification leaves a design
          choice, together with the reason and the tests that pin it.
        - [spec-audit.md](spec-audit.md) — the rolling audit of landed implementation
          evidence against the specification. It is a historical and current-state
          audit trail, not an operator guide.
        - [validation.md](validation.md) — the operator guide for repeating boot,
          hosted user-mode, macOS integration, conformance and release-packaging
          validation without mistaking one evidence class for another.

        Package-owned specifications and wire formats remain beside their packages.
        In particular, the end-to-end boot harness owns
        [../conformance/e2e/README.md](../conformance/e2e/README.md) and the generated
        boundary ledger
        [../conformance/e2e/boundaries.tsv](../conformance/e2e/boundaries.tsv); release
        packaging owns [../packaging/README.md](../packaging/README.md). This index
        links those documents rather than copying their detailed contracts.
        """#)

        DocText("Status discipline").docHeading(1).tocID("status-discipline")

        DocMarkdown(#"""
        Tarwin is still release-blocked. Hosted user-mode execution on macOS is real
        development evidence, but it is not native hardware acceptance and not a
        substitute for the reference-ISA conformance and performance gates. QEMU boots
        that stop at a recorded implementation boundary are evidence of the current
        boundary, not evidence that the rest of the chain works. A tool or emulator
        missing from a host produces missing harness evidence, not a passing result.

        When implementation behavior or validation harnesses change, update the
        relevant package document and the appropriate ledger in this directory in the
        same request. Do not edit `conformance/e2e/boundaries.tsv` by hand; it is
        rewritten only by the boot harness's recording mode when a boot boundary has
        actually moved.
        """#)

        // tarwin-operator-conversion-source-end

        DocText(#"""
        Conversion note: the source index above is contiguous and exactly as written. In this DocKit tree the linked end-to-end boot validation and release-packaging contracts are additionally represented by the full-fidelity pages listed below; `boundaries.tsv` remains generated harness data rather than documentation content.
        """#)

        DocText("Navigation").docHeading(1).tocID("pages")
        DocText("Documentation navigation is derived from each area’s books and chapters.")

        DocText("Conversion coverage").docHeading(1).tocID("conversion-coverage")

        DocText(#"""
        This ledger tracks remaining Tarwin documentation sources and their
        conversion states. The verifier checks the source-to-page pairs and
        the recorded state of each source; migrated pages belong to DocKit
        books and chapters, which supply the site navigation.
        """#)

        DocText(#"""
        The remaining markdown sources retain their individual conversion states. The typed site owns the migrated implementation decisions.
        """#)

        DocText(#"""
        The verifier in `validation/verification` checks source and converted
        page content, heading anchors, the source inventory and conversion
        states and legacy page paths. The shared DocKit compiler validates
        article membership in books. The one-pair converter and batch repair
        tool preserve additive documentation after the conversion boundary and
        refuse unsafe rewrites.
        """#)

        DocText(#"""
        `docs/README.md` — converted into this index page, `tarwin`, in `TarwinDocumentationIndex.swift`. Conversion note: the first heading is the page title, `Status discipline` is a typed DocKit heading, and every remaining nonblank source line is preserved contiguously and in order in DocKit markdown nodes, including the original markdown links and line wrapping. A separate conversion note after the complete source explains how the linked package-owned contracts are represented in this tree; no source statement is intentionally dropped.
        """#)

        DocText(#"""
        `docs/validation.md` — converted to `validation/ValidationGuide.swift` as page `tarwin/validation`. Conversion note: the first heading is the page title, lower-level headings are typed DocKit headings, and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including tables, links, bullets and command blocks.
        """#)

        DocText(#"""
        `conformance/README.md` — converted to `validation/AcceptanceConformance.swift` as page `tarwin/validation/acceptance`. Conversion note: the first heading is the page title, lower-level headings are typed DocKit headings, and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including the v6 receipt, reference-evidence, performance-health and machine-readable row contracts.
        """#)

        DocText(#"""
        `conformance/fuzz/README.md` — converted to `validation/MalformedInputHarnesses.swift` as page `tarwin/validation/malformed-input-harnesses`. Conversion note: the first heading is the page title and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including the large target, surface, package and oracle tables.
        """#)

        DocText(#"""
        `conformance/guest/README.md` — converted to `validation/ConformanceGuest.swift` as page `tarwin/validation/conformance-guest`. Conversion note: the first heading is the page title, lower-level headings are typed DocKit headings, and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including nested suite detail and tables.
        """#)

        DocText(#"""
        `conformance/hosted-e2e/README.md` — converted to `validation/HostedIOAcceptance.swift` as page `tarwin/validation/hosted-io-acceptance`. Conversion note: the first heading is the page title, lower-level headings are typed DocKit headings, and every remaining nonblank source line is preserved in order in DocKit markdown nodes.
        """#)

        DocText(#"""
        `conformance/scale/README.md` — converted to `validation/MassiveScaleConformance.swift` as page `tarwin/validation/massive-scale-conformance`. Conversion note: the first heading is the page title and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including the sustained-population table.
        """#)

        DocText(#"""
        `conformance/tarwind-hosted/README.md` — converted to `validation/HostedCompositionChecks.swift` as page `tarwin/validation/hosted-composition-checks`. Conversion note: the first heading is the page title and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including the hosted-case/suite table and hosted-evidence warning.
        """#)

        DocText(#"""
        `tarwin-arch-hosted/conformance/README.md` — converted to `validation/HostedConformanceExecution.swift` as page `tarwin/validation/hosted-conformance-execution`. Conversion note: the first heading is the page title, lower-level headings are typed DocKit headings, and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including runner commands, capture formats, outcome tables and machine requirements.
        """#)

        DocText(#"""
        `conformance/e2e/README.md` — converted to `package-owned/EndToEndBootValidation.swift` as page `tarwin/boot/end-to-end-validation`. Conversion note: the first heading is the page title, lower-level headings are typed DocKit headings, and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including the stages table, numbered and nested lists and command examples. The generated boundary ledger `boundaries.tsv` remains harness data outside the documentation conversion.
        """#)

        DocText(#"""
        `packaging/README.md` — converted to `package-owned/ReleasePackaging.swift` as page `tarwin/release-packaging`. The landed `packaging` shard also provides subsystem-oriented navigation at `tarwin/packaging`, `tarwin/packaging/mirror-distribution`, `tarwin/packaging/release-artifacts` and `tarwin/packaging/operations`; those pages are additive navigation and context, not a reason to drop or compress the exact package-owned conversion. Conversion note: in the exact operator conversion the first heading is the page title, lower-level headings are typed DocKit headings, and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including command blocks, bullets and the complete library inventory.
        """#)

        DocText("Package-owned validation probe conversions").docHeading(2).tocID("conversion-package-owned-validation")

        DocText(#"""
        `drivers/virtio/tests/GuestController/README.md` — converted to `package-owned/VirtioGuestControllerValidation.swift` as page `tarwin/validation/virtio-guest-controller`.
        `tarboot/tests/AArch64TransferProbe/README.md` — converted to `package-owned/AArch64TransferProbeValidation.swift` as page `tarwin/validation/aarch64-transfer-probe`.
        `tarboot/tests/FirmwareProbe/README.md` — converted to `package-owned/FirmwareProbeValidation.swift` as page `tarwin/validation/uefi-firmware-interop`.
        `tarboot/tests/RV64TransferProbe/README.md` — converted to `package-owned/RV64TransferProbeValidation.swift` as page `tarwin/validation/rv64-transfer-probe`.
        `tarboot/tests/VHEProbe/README.md` — converted to `package-owned/VHEProbeValidation.swift` as page `tarwin/validation/vhe-host-exception-probe`.
        `tarboot/tests/X64TransferProbe/README.md` — converted to `package-owned/X64TransferProbeValidation.swift` as page `tarwin/validation/x64-transfer-probe`.
        `tarwin-block/hosted/tarwin-block-hosted/README.md` — converted to `package-owned/HostedBlockDeviceValidation.swift` as page `tarwin/validation/hosted-block-device`.
        `tarwin-loader/hosted/README.md` — converted to `package-owned/HostedImageLoadingValidation.swift` as page `tarwin/validation/hosted-image-loading`.
        `tarwin-loader/tests/LoaderExecutionProbe/README.md` — converted to `package-owned/LoaderExecutionProbeValidation.swift` as page `tarwin/validation/loader-execution-probe`.
        `tarwin-loader/SIGN-FIXTURE.md` — converted to `package-owned/SignFixtureValidation.swift` as page `tarwin/validation/qemu-signing-fixture`.
        `tarwin-probe/tests/NativeHitProbe/README.md` — converted to `package-owned/NativeHitProbeValidation.swift` as page `tarwin/validation/native-hit-probe`.
        `tarwin-security/tests/SecurityExecutionProbe/README.md` — converted to `package-owned/SecurityExecutionProbeValidation.swift` as page `tarwin/validation/security-execution-probe`.
        `tarwin-security/tests/SpeculationExecutionProbe/README.md` — converted to `package-owned/SpeculationExecutionProbeValidation.swift` as page `tarwin/validation/speculation-execution-probe`.
        `tarwin-syscall/hosted/README.md` — converted to `package-owned/HostedGateProtocolValidation.swift` as page `tarwin/validation/hosted-gate-protocol`.
        `tarwin-syscall/tests/ExecutionProbe/README.md` — converted to `package-owned/ExecutionProbeValidation.swift` as page `tarwin/validation/execution-code-firmware-guest`.
        `tarwin-syscall/tests/UserTrapProbe/README.md` — converted to `package-owned/UserTrapProbeValidation.swift` as page `tarwin/validation/user-trap-probe`.
        `trfs/hosted/trfs-hosted/README.md` — converted to `package-owned/HostedTRFSValidation.swift` as page `tarwin/validation/hosted-trfs-mount-shared-folders`.
        `trfs/tests/GuestIO/README.md` — converted to `package-owned/GuestIOValidation.swift` as page `tarwin/validation/debug-guest-storage-check`.

        Conversion note for this probe and hosted-harness group: first markdown headings are represented exactly by page titles, lower-level headings are typed DocKit headings with stable anchors, and every remaining nonblank source line is preserved in order in DocKit markdown nodes. Tables, command blocks, links, bullets, indentation and limitation statements therefore remain source text rather than summaries.
        """#)

        DocText("Additional package-owned operator conversions").docHeading(2).tocID("conversion-additional-package-owned-operator")

        DocText(#"""
        `tarboot/soc/README.md` — converted to `package-owned/SoCChainOperatorContract.swift` as page `tarwin/boot/soc-chain-operator-contract`. The landed `tarboot` shard remains additive subsystem navigation; this package-owned page is the exact line-preserving conversion.
        """#)

        DocText(#"""
        `tarboot/uefi/README.md` — converted to `package-owned/UEFIChainOperatorContract.swift` as page `tarwin/boot/uefi-chain-operator-contract`. The landed `tarboot` shard remains additive subsystem navigation; this package-owned page is the exact line-preserving conversion.
        """#)

        DocText(#"""
        `tarwin-update/README.md` — converted to `package-owned/UpdateOperatorContract.swift` as page `tarwin/update/operator-contract`. The landed `tarwin-update` shard remains additive subsystem navigation; this package-owned page is the exact line-preserving conversion.
        """#)

        DocText(#"""
        `kcore/PLATFORM.md` — converted to `package-owned/PlatformImplementationStatus.swift` as page `tarwin/validation/platform-implementation-status`.
        """#)

        DocText(#"""
        `tarwin-image/README.md` — converted to `package-owned/ImageOperatorContract.swift` as page `tarwin/image/operator-contract`. The landed `tarwin-image` shard remains additive subsystem navigation; this package-owned page is the exact line-preserving conversion.
        """#)

        DocText(#"""
        `tarwin-panic/README.md` — converted to `package-owned/PanicRecoveryOperatorContract.swift` as page `tarwin/panic/operator-contract`. The landed `tarwin-panic` shard remains additive subsystem navigation; this package-owned page is the exact line-preserving conversion.
        """#)

        DocText(#"""
        Conversion note for these six operator contracts: the first markdown heading is represented exactly by each page title, lower-level markdown headings outside fenced code become typed DocKit headings with stable anchors, and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including file inventory tables, command blocks, validation equipment requirements, embedded-compile boundaries, evidence exclusions and QEMU probe limitations.
        """#)

        DocText("Remaining package-owned operator README conversions").docHeading(2).tocID("conversion-package-owned-operator-readmes")

        DocText(#"""
        `drivers/acpi-ec/README.md` — converted to `package-owned/TarwinDriversAcpiEcOperatorContract.swift` as page `tarwin/drivers/acpi-ec/operator-contract`.
        `drivers/acpi-power/README.md` — converted to `package-owned/TarwinDriversAcpiPowerOperatorContract.swift` as page `tarwin/drivers/acpi-power/operator-contract`.
        `drivers/acpi-thermal/README.md` — converted to `package-owned/TarwinDriversAcpiThermalOperatorContract.swift` as page `tarwin/drivers/acpi-thermal/operator-contract`.
        `drivers/adreno-gpu/README.md` — converted to `package-owned/TarwinDriversAdrenoGpuOperatorContract.swift` as page `tarwin/drivers/adreno-gpu/operator-contract`.
        `drivers/gpio/README.md` — converted to `package-owned/TarwinDriversGpioOperatorContract.swift` as page `tarwin/drivers/gpio/operator-contract`.
        `drivers/hid-sensors/README.md` — converted to `package-owned/TarwinDriversHidSensorsOperatorContract.swift` as page `tarwin/drivers/hid-sensors/operator-contract`.
        `drivers/i2c-designware/README.md` — converted to `package-owned/TarwinDriversI2cDesignwareOperatorContract.swift` as page `tarwin/drivers/i2c-designware/operator-contract`.
        `drivers/i2c-hid/README.md` — converted to `package-owned/TarwinDriversI2cHidOperatorContract.swift` as page `tarwin/drivers/i2c-hid/operator-contract`.
        `drivers/input/README.md` — converted to `package-owned/TarwinDriversInputOperatorContract.swift` as page `tarwin/drivers/input/operator-contract`.
        `drivers/mac-audio/README.md` — converted to `package-owned/TarwinDriversMacAudioOperatorContract.swift` as page `tarwin/drivers/mac-audio/operator-contract`.
        `drivers/mac-display/README.md` — converted to `package-owned/TarwinDriversMacDisplayOperatorContract.swift` as page `tarwin/drivers/mac-display/operator-contract`.
        `drivers/mac-hid/README.md` — converted to `package-owned/TarwinDriversMacHidOperatorContract.swift` as page `tarwin/drivers/mac-hid/operator-contract`.
        `drivers/mac-power/README.md` — converted to `package-owned/TarwinDriversMacPowerOperatorContract.swift` as page `tarwin/drivers/mac-power/operator-contract`.
        `drivers/metal-gpu/README.md` — converted to `package-owned/TarwinDriversMetalGpuOperatorContract.swift` as page `tarwin/drivers/metal-gpu/operator-contract`.
        `drivers/nvme/README.md` — converted to `package-owned/TarwinDriversNvmeOperatorContract.swift` as page `tarwin/drivers/nvme/operator-contract`.
        `drivers/pinctrl/README.md` — converted to `package-owned/TarwinDriversPinctrlOperatorContract.swift` as page `tarwin/drivers/pinctrl/operator-contract`.
        `drivers/platform/README.md` — converted to `package-owned/TarwinDriversPlatformOperatorContract.swift` as page `tarwin/drivers/platform/operator-contract`.
        `drivers/ps2/README.md` — converted to `package-owned/TarwinDriversPs2OperatorContract.swift` as page `tarwin/drivers/ps2/operator-contract`.
        `drivers/rtc/README.md` — converted to `package-owned/TarwinDriversRtcOperatorContract.swift` as page `tarwin/drivers/rtc/operator-contract`.
        `drivers/scmi/README.md` — converted to `package-owned/TarwinDriversScmiOperatorContract.swift` as page `tarwin/drivers/scmi/operator-contract`.
        `drivers/tvgpu/README.md` — converted to `package-owned/TarwinDriversTvgpuOperatorContract.swift` as page `tarwin/drivers/tvgpu/operator-contract`.
        `drivers/ufs/README.md` — converted to `package-owned/TarwinDriversUfsOperatorContract.swift` as page `tarwin/drivers/ufs/operator-contract`.
        `drivers/usb-audio/README.md` — converted to `package-owned/TarwinDriversUsbAudioOperatorContract.swift` as page `tarwin/drivers/usb-audio/operator-contract`.
        `drivers/usb-bluetooth/README.md` — converted to `package-owned/TarwinDriversUsbBluetoothOperatorContract.swift` as page `tarwin/drivers/usb-bluetooth/operator-contract`.
        `drivers/usb-ccid/README.md` — converted to `package-owned/TarwinDriversUsbCcidOperatorContract.swift` as page `tarwin/drivers/usb-ccid/operator-contract`.
        `drivers/usb-dfu/README.md` — converted to `package-owned/TarwinDriversUsbDfuOperatorContract.swift` as page `tarwin/drivers/usb-dfu/operator-contract`.
        `drivers/usb-net/README.md` — converted to `package-owned/TarwinDriversUsbNetOperatorContract.swift` as page `tarwin/drivers/usb-net/operator-contract`.
        `drivers/usb-printer/README.md` — converted to `package-owned/TarwinDriversUsbPrinterOperatorContract.swift` as page `tarwin/drivers/usb-printer/operator-contract`.
        `drivers/usb-serial/README.md` — converted to `package-owned/TarwinDriversUsbSerialOperatorContract.swift` as page `tarwin/drivers/usb-serial/operator-contract`.
        `drivers/usb-storage/README.md` — converted to `package-owned/TarwinDriversUsbStorageOperatorContract.swift` as page `tarwin/drivers/usb-storage/operator-contract`.
        `drivers/usb-typec/README.md` — converted to `package-owned/TarwinDriversUsbTypecOperatorContract.swift` as page `tarwin/drivers/usb-typec/operator-contract`.
        `drivers/usb-video/README.md` — converted to `package-owned/TarwinDriversUsbVideoOperatorContract.swift` as page `tarwin/drivers/usb-video/operator-contract`.
        `drivers/usb/README.md` — converted to `package-owned/TarwinDriversUsbOperatorContract.swift` as page `tarwin/drivers/usb/operator-contract`.
        `drivers/usb4/README.md` — converted to `package-owned/TarwinDriversUsb4OperatorContract.swift` as page `tarwin/drivers/usb4/operator-contract`.
        `drivers/virtio/README.md` — converted to `package-owned/TarwinDriversVirtioOperatorContract.swift` as page `tarwin/drivers/virtio/operator-contract`.
        `libtessera/README.md` — converted to `package-owned/TarwinLibtesseraOperatorContract.swift` as page `tarwin/libtessera/operator-contract`.
        `tarwin-arch-hosted/README.md` — converted to `package-owned/TarwinArchHostedOperatorContract.swift` as page `tarwin/arch-hosted/operator-contract`.
        `tarwin-block/README.md` — converted to `package-owned/TarwinBlockOperatorContract.swift` as page `tarwin/block/operator-contract`.
        `tarwin-block/kernel-ports/README.md` — converted to `package-owned/TarwinBlockKernelPortsOperatorContract.swift` as page `tarwin/block/kernel-ports/operator-contract`.
        `tarwin-block/qos/README.md` — converted to `package-owned/TarwinBlockQosOperatorContract.swift` as page `tarwin/block/qos/operator-contract`.
        `tarwin-block/qos/kernel/README.md` — converted to `package-owned/TarwinBlockQosKernelOperatorContract.swift` as page `tarwin/block/qos/kernel/operator-contract`.
        `tarwin-block/qos/lifecycle-consumer/README.md` — converted to `package-owned/TarwinBlockQosLifecycleConsumerOperatorContract.swift` as page `tarwin/block/qos/lifecycle-consumer/operator-contract`.
        `tarwin-device/README.md` — converted to `package-owned/TarwinDeviceOperatorContract.swift` as page `tarwin/device/operator-contract`.
        `tarwin-device/device-memory/README.md` — converted to `package-owned/TarwinDeviceDeviceMemoryOperatorContract.swift` as page `tarwin/device/device-memory/operator-contract`.
        `tarwin-device/restart-paths/README.md` — converted to `package-owned/TarwinDeviceRestartPathsOperatorContract.swift` as page `tarwin/device/restart-paths/operator-contract`.
        `tarwin-device/restart/README.md` — converted to `package-owned/TarwinDeviceRestartOperatorContract.swift` as page `tarwin/device/restart/operator-contract`.
        `tarwin-gpu/README.md` — converted to `package-owned/TarwinGpuOperatorContract.swift` as page `tarwin/gpu/operator-contract`.
        `tarwin-gpu/kmetal-driver/README.md` — converted to `package-owned/TarwinGpuKmetalDriverOperatorContract.swift` as page `tarwin/gpu/kmetal-driver/operator-contract`.
        `tarwin-loader/w0/README.md` — converted to `package-owned/TarwinLoaderW0OperatorContract.swift` as page `tarwin/loader/w0/operator-contract`.
        `tarwin-power/README.md` — converted to `package-owned/TarwinPowerOperatorContract.swift` as page `tarwin/power/operator-contract`.
        `tarwin-security/random/README.md` — converted to `package-owned/TarwinSecurityRandomOperatorContract.swift` as page `tarwin/security/random/operator-contract`.
        `tarwin-task/README.md` — converted to `package-owned/TarwinTaskOperatorContract.swift` as page `tarwin/task/operator-contract`.
        `trfs/README.md` — converted to `package-owned/TarwinTrfsOperatorContract.swift` as page `tarwin/trfs/operator-contract`.
        `trfs/external-reference/README.md` — converted to `package-owned/TarwinTrfsExternalReferenceOperatorContract.swift` as page `tarwin/trfs/external-reference/operator-contract`.
        `trfs/journal/README.md` — converted to `package-owned/TarwinTrfsJournalOperatorContract.swift` as page `tarwin/trfs/journal/operator-contract`.


        Conversion note for this operator-contract group: first markdown headings are represented exactly by page titles, lower-level headings outside fenced code are typed DocKit headings with stable anchors, and every remaining nonblank source line is preserved in order in DocKit markdown nodes. File inventories, architecture boundaries, validation commands, performance caveats, host-equipment requirements and unimplemented-surface statements therefore remain source text rather than summaries.
        """#)

        DocText("Package-owned architecture, wire and decision-source conversions").docHeading(2).tocID("conversion-package-owned-source-contracts")

        DocText(#"""
        `TARWIN-CHANGES.md` — converted to `package-owned/TarwinChangeHistory.swift` as page `tarwin/changes`.
        `tarwin-boot/decisions.md` — converted to `package-owned/TarwinBootPackageDecisionProposals.swift` as page `tarwin/boot/package-decision-proposals`.
        `tarwin-gpu/MosaicDisplay.md` — converted to `package-owned/MosaicDisplayParavirtualPresentation.swift` as page `tarwin/gpu/mosaic-display-paravirtual-presentation`.
        `tarwin-loader/IMAGE-WIRE.md` — converted to `package-owned/NativeImageWireSourceContract.swift` as page `tarwin/loader/native-image-wire-source-contract`.
        `tarwin-loader/INTEGRITY.md` — converted to `package-owned/ExecutablePageIntegritySourceContract.swift` as page `tarwin/loader/executable-page-integrity-source-contract`.
        `tarwin-object/decisions.md` — converted to `package-owned/TarwinObjectPackageDecisionProposals.swift` as page `tarwin/object/package-decision-proposals`.
        `tarwin-panic/decisions.md` — converted to `package-owned/TarwinPanicPackageDecisionProposals.swift` as page `tarwin/panic/package-decision-proposals`.
        `tarwin-power/decisions.md` — converted to `package-owned/TarwinPowerPackageDecisionProposals.swift` as page `tarwin/power/package-decision-proposals`.
        `tarwin-probe/decisions.md` — converted to `package-owned/TarwinProbePackageDecisionProposals.swift` as page `tarwin/probe/package-decision-proposals`.
        `tarwin-security/decisions.md` — converted to `package-owned/TarwinSecurityPackageDecisionProposals.swift` as page `tarwin/security/package-decision-proposals`.
        `tarwin-sync/decisions.md` — converted to `package-owned/TarwinSyncPackageDecisionProposals.swift` as page `tarwin/sync/package-decision-proposals`.
        `tarwin-syscall/decisions.md` — converted to `package-owned/TarwinSyscallPackageDecisionProposals.swift` as page `tarwin/syscall/package-decision-proposals`.
        `tarwin-task/decisions.md` — converted to `package-owned/TarwinTaskPackageDecisionProposals.swift` as page `tarwin/task/package-decision-proposals`.
        `tarwin-time/decisions.md` — converted to `package-owned/TarwinTimePackageDecisionProposals.swift` as page `tarwin/time/package-decision-proposals`.
        `tarwin-trace/decisions.md` — converted to `package-owned/TarwinTracePackageDecisionProposals.swift` as page `tarwin/trace/package-decision-proposals`.
        `tarwin-update/decisions.md` — converted to `package-owned/TarwinUpdatePackageDecisionProposals.swift` as page `tarwin/update/package-decision-proposals`.
        `trfs/TRFS.md` — converted to `package-owned/TrfsSpecificationSourceContract.swift` as page `tarwin/trfs/specification-source-contract`.
        `tvmm/ANDROID.md` — converted to `package-owned/TvmmAndroidWindowBridge.swift` as page `tarwin/tvmm/android-window-bridge`.

        Conversion note for this package-owned source-contract group: first markdown headings are represented exactly by page titles, lower-level headings outside fenced code are typed DocKit headings with stable anchors, and every remaining nonblank source line is preserved in order in DocKit markdown nodes. Release-history detail, proposed-decision records, wire-format tables, object ownership rules, composition sequencing, embedded command blocks, status caveats and platform limitations therefore remain source text rather than summaries.
        """#)

        DocText(#"""
        `docs/coverage.md` — converted into the `coverage` shard. `CoverageLedger.swift` carries the opening ledger, `EvidenceAndOpenGates.swift` the closing evidence caveats and open gates, and the sequence shards carry the intermediate requirement-by-requirement rows contiguously through the source file; tables and source links remain flattened under the current DocKit core surface.
        """#)

        DocText(#"""
        Tarwin's implementation decisions are organized into typed subsystem guides. Each guide retains the decisions and their rationale in separately addressable sections. Cross-cutting repository decisions and their implementation evidence are maintained in the repository documentation package.
        """#)

        DocText(#"""
        `docs/spec-audit.md` — in progress. The foundation and systems shards cover the normative ledger sections §1–§35. The unrepresented source material is the historical fold narrative before `Editing this file`; the editing-rules, status-word and overall-status front matter; ledger sections §36 Implementation plan, §37 Appendix A: layouts and §38 Appendix B: decisions; and the trailing boundary-protocol, specification-correction and open-question appendices. Because those ranges are not fully represented in the shard, the source is not marked converted.
        """#)

        DocText("Unreconciled package-owned markdown inventory").docHeading(2).tocID("unreconciled-package-owned-markdown")

        DocText(#"""
        At this ledger revision the package-owned unreconciled inventory is empty. Every markdown source formerly listed here now has an exact full-fidelity conversion entry above. This does not mark `docs/spec-audit.md` converted: that central audit source remains in progress for the historical fold narrative and trailing appendices named in its own ledger entry. If a new markdown document appears beside a Tarwin package, it belongs in this inventory until the conversion owner proves and records the exact page or pages in the same request.
        """#)
    }
}

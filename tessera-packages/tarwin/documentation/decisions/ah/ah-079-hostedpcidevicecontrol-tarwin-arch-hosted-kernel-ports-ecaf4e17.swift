import DocKit

/// DocKit conversion of `AH-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-079 — HostedPCIDeviceControl (tarwin-arch-hosted/kernel-ports/Sources/TarwinArchHostedDevice/P…", path: "tarwin/decisions/ah/ah-079-hostedpcidevicecontrol-tarwin-arch-hosted-kernel-ports-ecaf4e17")
enum DecisionAH079HostedpcidevicecontrolTarwinArchHostedKernelPortsECAF4E17 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HostedPCIDeviceControl` (`tarwin-arch-hosted/kernel-ports/Sources/TarwinArchHostedDevice/PCIDeviceControl.swift`) is the single noncopyable power-plus-reset hardware handle of one hosted PCI function. Its power side writes the PCI power-management state bits at the function's PMCSR, reports D1 and D2 unsupported because the hosted function model does not offer them, writes D3hot before D3cold, and uses bit 10 of the bridge's Slot Control register as the power-domain fact when the slot is power-controlled. A fixed-power slot has no D3cold and the target is refused before the bus state is changed. While slot power is off, readback is D3cold from the slot evidence; while the function is recovering, no configuration completion is `uncertain` rather than a guessed state. Its reset side is a `PciFunctionReset<HostedPCIResetBus>` stored in the same handle, so one value satisfies the device kernel's combined `DevicePowerHardware & DeviceResetHardware` requirement without duplicating tarwin-device sequencing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 19.6 requires one device hardware handle to order bus and power-domain evidence and to perform the exact reset kind, but does not say how a hosted PCI function exposes slot power. The hosted hierarchy already models PMCSR recovery, slot-power removal and cold-reset recovery; the adapter therefore translates each primitive access and leaves ordering and retry to tarwin-device. Refusing unsupported states before writing preserves the protocol's definite-no-change rule, and using slot evidence for D3cold avoids reading a configuration space that cannot complete while power is off. `HostedPCIDeviceControlTests` covers D3hot recovery, D3cold power removal and restoration after real reset recovery, fixed-slot and D1 refusals, the same handle completing a function reset, and control cost with 2 and 32 populated root-bus functions.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2741, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

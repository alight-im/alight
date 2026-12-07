import DocKit

/// DocKit conversion of `AH-080` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-080 — Hosted PCI hot-plug slots model the register behavior tarwin-device's PciHotPlugSlot…", path: "tarwin/decisions/ah/ah-080-hosted-pci-hot-plug-slots-model-the-register-0bb9ca3b")
enum DecisionAH080HostedPciHotPlugSlotsModel0BB9CA3B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted PCI hot-plug slots model the register behavior tarwin-device's `PciHotPlugSlot` consumes, rather than only a presence bit. `HostedPCISlotFeatures` states whether a slot has an attention button, indicators, surprise removal, command-completion reporting and link-active reporting, plus its physical slot number; the defaults describe a fully featured hot-plug slot. Link Capabilities bit 20 and Slot Capabilities bits 0, 1, 3, 4, 5, 6, 18 and 19+ are the corresponding hardware facts. A Slot Control write that changes a writable field completes after `HostedPCITiming.slotCommandTicks` unless the slot does not report completion; card insertion starts link training only while slot power is on, and Link Status bit 13 rises after `linkTrainingTicks`. `pressAttentionButton` latches the button event, while `injectSlotPowerFault` latches the fault, removes power regardless of the control bit and cold-resets the card until `clearSlotPowerFault`; if software is still asking for power when the fault clears, recovery and link training start again. Hot-plug completion and link state are refreshed only for the port whose configuration space is being touched or whose model operation is invoked, never by scanning the hierarchy.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 18.2 and 19.6 make PCI Express hot-plug a hardware-defined sequencing problem, but do not prescribe how a hosted test harness presses a button or injects a power fault. The hosted hierarchy is the register hardware, so these facts and timings belong in the machine model while tarwin-device owns the state machine. Lazy per-port refresh preserves the hierarchy-size independence required of hosted device access; the existing PCI scale benchmark measures configuration, memory, message and insertion cost. `HostedPCIHotPlugTests` runs the real `PciHotPlugSlot` through discovery, power-on after the required off time, link training, arrival, attention-button release and orderly removal, and a persistent power fault.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2846, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

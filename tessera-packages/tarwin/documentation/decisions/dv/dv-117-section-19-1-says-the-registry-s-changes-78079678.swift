import DocKit

/// DocKit conversion of `DV-117` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-117 — Section 19.1 says the registry's changes include hot-plug, removal and surprise removal…", path: "tarwin/decisions/dv/dv-117-section-19-1-says-the-registry-s-changes-78079678")
enum DecisionDV117Section191SaysTheRegistry78079678 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 19.1 says the registry's changes include hot-plug, removal and surprise removal and does not say what tells the kernel that a card arrived or left. `PciHotPlugSlot` (`tarwin-device/Sources/TarwinDevice/PciHotPlug.swift`) is the controller of one PCI Express native hot-plug slot (a root or downstream port whose Slot Capabilities say hot-plug capable), over the mediated configuration bus of the reset sequence. It reports three things to the registry's owner: `arrived` once the slot is powered, its link is active (or, on a port that does not report it, one second has passed), 100 ms more have passed and function 0 answers with an identity; `removalRequested` five seconds after one press of the attention button that no second press cancelled; and `removed`, orderly after the owner stopped the driver and called `release`, surprise as soon as presence, the link or slot power is lost under a running card. It writes one Slot Control command at a time and waits for Command Completed, for one second at most, before the next; keeps a slot off for one second before powering it again; powers a slot off and lights its attention indicator when the link never comes up, the card never answers or power faults; and brings a present card up again after a lost link. A press together with a presence change on an empty slot is one insertion. Latch sensors and interlocks, ACPI and SHPC hot-plug, and Thunderbolt are not handled.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The waits and the indicator states are those of the PCI Express hot-plug model (base specification section 6.7), which is what the hardware and its users expect; a port may press the button itself on insertion, so the press cannot count as a removal request. A surprise removal is reported in the same call that sees it and before any register is written, because section 19.6 has pending operations complete with `DeviceRemoved` and nothing the controller writes afterwards is worth delaying that. Power stays on between `removalRequested` and `release` because a driver stops in order only while its device still answers. The controller is a polled state machine with no sleep, allocation or lock, like the reset sequence (DV-115), so it runs from the port's interrupt and a timer in the kernel profile.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2687, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

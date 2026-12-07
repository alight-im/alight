import DocKit

/// DocKit conversion of `DV-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-002 — DeviceSlot.setPowerState uses PCI numbering on the private syscall wire (D0 = 0 through…", path: "tarwin/decisions/dv/dv-002-deviceslot-setpowerstate-uses-pci-numbering-on-the-private-3ad44558")
enum DecisionDV002DeviceslotSetpowerstateUsesPciNumberingOn3AD44558 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DeviceSlot.setPowerState` uses PCI numbering on the private syscall wire (D0 = 0 through D3cold = 4); enumeration must include D0 in every power mask. Powering up configures the firmware/power domain before the bus write, while powering down writes the bus state before changing the domain. `DeviceSlot.reset` uses function = 1, bus = 2 and platform = 3, never substituting another kind; uncertain power/reset completion is retried at the same primitive and a different power target or reset kind cannot supersede it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.2 names the operations and state/reset kinds but not the private syscall encoding, serialization or uncertainty semantics. Domain-before-device power-up and device-before-domain power-down is the only ordering consistent with firmware power domains and PCI power management. Exact-kind reset and idempotent retry avoid a broader reset or a duplicated reset being caused by a lost acknowledgement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1068, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

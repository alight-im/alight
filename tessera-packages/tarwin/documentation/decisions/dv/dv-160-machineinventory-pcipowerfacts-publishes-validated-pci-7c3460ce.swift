import DocKit

/// DocKit conversion of `DV-160` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-160 — MachineInventory.pciPowerFacts publishes validated PCI power-management facts by…", path: "tarwin/decisions/dv/dv-160-machineinventory-pcipowerfacts-publishes-validated-pci-7c3460ce")
enum DecisionDV160MachineinventoryPcipowerfactsPublishesValidatedPci7C3460CE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `MachineInventory.pciPowerFacts` publishes validated PCI power-management facts by function location from the same enumeration transaction that discovered the function. A valid function with no power capability carries an exact zero-capability D0-only entry; malformed, unreadable, duplicated or unknown-version evidence has no entry even though the device remains enumerated at D0. Power-control composition constructs `PciFunctionPower` from this inventory rather than rescanning configuration space, and a missing entry is a fail-closed power-access refusal.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PCI power state and capability evidence must remain the facts enumeration validated, but Tarwin does not specify where long-lived machine inventory carries them. Rescanning after enumeration can observe capability-list mutation caused by the device or by power transitions, so the absence of validated facts must mean no power access rather than implicit D0 support. Test: `MachineInventoryTests` validated, absent-capability and malformed-chain cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 82, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

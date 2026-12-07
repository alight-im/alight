import DocKit

/// DocKit conversion of `BO-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-014 — Arm an inactive-slot update only after its boot set and system snapshot are completely…", path: "tarwin/decisions/bo/bo-014-arm-an-inactive-slot-update-only-after-its-238ee097")
enum DecisionBO014ArmAnInactiveSlotUpdateOnly238EE097 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Arm an inactive-slot update only after its boot set and system snapshot are completely installed and independently verified: one atomic protected-state transition activates that slot, resets it to three tries and clears its success bit, while the other slot is preserved as fallback. An exactly committed arming may be read back idempotently; any other attempt to rearm the active slot, malformed state or uncertain persistence fails closed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.5 fixes the initial try count and §29.1 requires the update service to mark the inactive slot next, but neither defines the state transition or power-loss semantics. Making the transition explicit prevents a replacement from inheriting the previous occupant's success evidence or consuming the fallback slot's state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 276, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

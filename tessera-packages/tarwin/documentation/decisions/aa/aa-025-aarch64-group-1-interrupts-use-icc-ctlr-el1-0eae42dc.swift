import DocKit

/// DocKit conversion of `AA-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-025 — aarch64 Group-1 interrupts use ICC_CTLR_EL1.EOImode separate-deactivation mode: IAR…", path: "tarwin/decisions/aa/aa-025-aarch64-group-1-interrupts-use-icc-ctlr-el1-0eae42dc")
enum DecisionAA025Aarch64Group1InterruptsUseIcc0EAE42DC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        aarch64 Group-1 interrupts use ICC_CTLR_EL1.EOImode separate-deactivation mode: IAR acknowledgement is followed by interrupt-source quiescence and controller masking, EOIR priority drop, and an explicit DIR deactivation before the exception frame is restored. `Interrupt.complete` re-enables the controller mask; it does not rely on a second hardware deactivation. The conformance probe treats an interrupt that remains pending only behind ICC_PMR as undelivered and requires the same pending interrupt, not a regenerated one, to arrive when the priority mask is lifted.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.2 requires acknowledge/mask/post/unmask ownership but does not choose the GIC's combined or separate end-of-interrupt modes. Separate deactivation is the only form that lets Tarwin make the architectural completion boundary explicit across level- and edge-triggered devices, while forbidding implicit reactivation from a driver unmask preserves the interrupt object's ownership rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1485, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

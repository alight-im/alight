import DocKit

/// DocKit conversion of `AA-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-014 — Host aarch64 deadlines use the EL2 physical timer CNTHP and the physical counter…", path: "tarwin/decisions/aa/aa-014-host-aarch64-deadlines-use-the-el2-physical-timer-2b5520ed")
enum DecisionAA014HostAarch64DeadlinesUseTheEl22B5520ED {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Host aarch64 deadlines use the EL2 physical timer CNTHP and the physical counter CNTPCT; the older virtual-counter accessor remains only for composition code that has proved the virtual offset. FEAT_RNG entropy uses RNDR for a raw word and RNDRRS when a reseeding read is required, and both are callable only after machine-wide RNG admission.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 5.1 and 5.2 make the generic timer and a hardware entropy source mandatory, while Tarwin runs its host kernel at EL2 under VHE. CNTHP is the architected EL2 physical timer; programming an EL1 timer would conflate host ownership with lower-level or guest state. The specification does not assign entropy-register roles, so separating raw and reseeding forms preserves the hardware distinction without weakening feature gating.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1473, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

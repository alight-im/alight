import DocKit

/// DocKit conversion of `AA-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-033 — On aarch64, kcore interrupt-masking spin locks use the GIC CPU-interface priority mask…", path: "tarwin/decisions/aa/aa-033-on-aarch64-kcore-interrupt-masking-spin-locks-use-e9376d74")
enum DecisionAA033OnAarch64KcoreInterruptMaskingSpinE9376D74 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On aarch64, kcore interrupt-masking spin locks use the GIC CPU-interface priority mask for ordinary interrupts, not DAIF, when a pseudo-NMI policy has been installed. Masking publishes `min(current ICC_PMR, policy.maskOrdinaryInterruptsPMR)` and returns the complete prior PMR as the restore token; numerically lower PMR values are more restrictive, so nesting never weakens an already stronger mask. Watchdog and profiling priorities above the ordinary mask therefore remain signalable inside short spin critical sections. DAIF masking remains reserved for exception entry, context switch, panic and other transitions that must quiesce every architected exception class.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15.1 requires interrupt-masking spin-lock variants while section 18.1 requires watchdog and profiling pseudo-NMIs. Masking all DAIF classes in every contended spin critical section would suppress exactly the evidence needed to diagnose a deadlocked CPU and would conflate ordinary driver interrupts with machine-check and debug control. Priority masking is sufficient because GICv3 is mandatory and all ordinary device interrupts arrive through it; carrying the exact PMR token preserves nested priority states without inventing a software nesting counter.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1496, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

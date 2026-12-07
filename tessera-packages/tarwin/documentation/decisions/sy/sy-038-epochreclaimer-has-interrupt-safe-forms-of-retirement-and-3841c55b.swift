import DocKit

/// DocKit conversion of `SY-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-038 — EpochReclaimer has interrupt-safe forms of retirement and advancement. retireInterrupts…", path: "tarwin/decisions/sy/sy-038-epochreclaimer-has-interrupt-safe-forms-of-retirement-and-3841c55b")
enum DecisionSY038EpochreclaimerHasInterruptSafeFormsOf3841C55B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `EpochReclaimer` has interrupt-safe forms of retirement and advancement. `retireInterrupts` masks before taking the reclaimer gate and restores immediately after releasing it. `advanceInterrupts` keeps the mask through only the bounded epoch-step/chain-cut critical section, restores the exact ticket before any reclaim callback, and hands back the same oldest-first bounded batch as `advance`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Epoch retirement and driven reclamation are used on object death, timer and idle paths where interrupt and lower-priority contexts can share one reclaimer. An unmasked gate acquisition has the same same-CPU interrupt deadlock shape as the sequence-lock fallback of SY-037. Reclaim callbacks are deliberately outside the masked section because they may free memory or re-enter other kernel facilities; only gate ownership needs interrupt exclusion. Tests: `EpochReclaimTests` interrupt retirement and advancement ordering cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 237, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

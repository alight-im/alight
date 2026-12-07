import DocKit

/// DocKit conversion of `AA-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-034 — Optional FEAT_TLBIRANGE invalidation is a machine-wide optimization over the mandatory…", path: "tarwin/decisions/aa/aa-034-optional-feat-tlbirange-invalidation-is-a-machine-wide-2f7ecae4")
enum DecisionAA034OptionalFeatTlbirangeInvalidationIsA2F7ECAE4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Optional FEAT_TLBIRANGE invalidation is a machine-wide optimization over the mandatory single-page inner-shareable broadcasts, never a correctness prerequisite. Tarwin exposes only exact 16 KiB non-LPA2 operands: ASID[63:48], TG=2, SCALE/NUM, TTL=0 and the 16 KiB page number in BADDR. A fixed-storage plan decomposes `[start,end)` without rounding outside it; because every range instruction covers an even number of pages, a final odd page uses the exact single-page operation. Use is gated on the cross-CPU feature intersection, and fallback remains the existing per-page broadcast loop.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 requires broadcast TLB maintenance where the architecture has it but does not specify how large contiguous unmaps avoid an instruction per page. The range encoding is architectural only when FEAT_TLBIRANGE is present, so it cannot replace the mandatory path. Keeping TTL at the no-hint value avoids making correctness depend on table-level inference, while exact interval decomposition preserves the memory-management rule that invalidation must cover every affected page without destroying unrelated translations.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1497, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

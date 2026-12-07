import DocKit

/// DocKit conversion of `KC-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-027 — PerCPUSectionLayout.requireBlockAlignment(_:) raises the alignment of every CPU's block…", path: "tarwin/decisions/kc/kc-027-percpusectionlayout-requireblockalignment-raises-the-3e2763ed")
enum DecisionKC027PercpusectionlayoutRequireblockalignmentRaisesThe3E2763ED {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PerCPUSectionLayout.requireBlockAlignment(_:)` raises the alignment of every CPU's block to a power of two the architecture states; it refuses zero and values that are not powers of two, and never lowers the alignment the placed variables need. `blockStride`, `validBlockBase` and `blockBase(forCPU:firstBlock:)` all follow it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.4 puts per-CPU variables in a block addressed from the per-CPU base, but the base register can have rules of its own that no variable's type expresses: aarch64 entry code loads stack tops through it and the block must sit at an address the entry can form. Stating the requirement in the layout keeps one source for the stride and the base check instead of a second rounding in each architecture.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1683, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

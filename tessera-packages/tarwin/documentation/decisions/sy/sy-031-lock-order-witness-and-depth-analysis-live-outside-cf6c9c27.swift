import DocKit

/// DocKit conversion of `SY-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-031 — Lock-order witness and depth analysis live outside LockOrderValidator's hot path in LockOrderDepth.", path: "tarwin/decisions/sy/sy-031-lock-order-witness-and-depth-analysis-live-outside-cf6c9c27")
enum DecisionSY031LockOrderWitnessAndDepthAnalysisCF6C9C27 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lock-order witness and depth analysis live outside `LockOrderValidator`'s hot path in `LockOrderDepth`. A witness is breadth-first reconstruction in caller storage: the output begins with the held class, takes the refused edge to the acquiring class, follows recorded edges back, and repeats the held class. Depth analysis is iterative Kahn ordering over the dense class matrix and reports the longest recorded order chain as a conservative capacity bound, not proof that the chain was simultaneously held.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.1 requires validation and `TARWIN-P0004` on cycles but does not define diagnostic depth. The validator's acquisition path must stay one matrix read in the common case, so witness reconstruction and quadratic depth measurement belong in a cold allocation-free analysis path. Edges are monotonic, making a found witness stable even while unrelated orders are still being recorded.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2985, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

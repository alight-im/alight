import DocKit

/// DocKit conversion of `ST-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-035 — Complete block DMA vector validation is split into basic checkVectors plus…", path: "tarwin/decisions/st/st-035-complete-block-dma-vector-validation-is-split-into-96929986")
enum DecisionST035CompleteBlockDmaVectorValidationIs96929986 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Complete block DMA vector validation is split into basic `checkVectors` plus `checkDisjointVectors`, whose caller supplies one writable u32 scratch word per vector. The scratch holds a heap-sorted index ordering, making pairwise-overlap rejection linearithmic without implicit allocation or mutation of the logical vector order.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A.4 requires exact pinned vector validation but does not represent scatter-list overlap or allocate validation memory. Overlapping pinned ranges can duplicate write payload, corrupt readback and multiply pin ownership even when every range is individually valid. Quadratic pairwise comparison is not acceptable at the protocol's 65,536-vector ceiling; sorting indices is the smallest fixed-context algorithm that preserves vector order semantics, while caller-owned scratch keeps §8.2 explicit allocation and resource accounting.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1524, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `MM-138` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-138 — Contiguous-reserve free extents are indexed as maximal runs in a length-then-address…", path: "tarwin/decisions/mm/mm-138-contiguous-reserve-free-extents-are-indexed-as-maximal-6b1dd733")
enum DecisionMM138ContiguousReserveFreeExtentsAreIndexed6B1DD733 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Contiguous-reserve free extents are indexed as maximal runs in a length-then-address AVL whose nodes live in the fixed per-frame metadata at each run head. The run length is duplicated at both edge frames, so allocation lower-bounds the requested length, release merges both neighbours in constant time, and splitting updates only edge metadata. Allocation is best fit by length (lowest address only as a tie-break), not lowest-address first fit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The contiguous reserve contract does not specify a placement policy, while Tarwin's performance rule forbids allocation or release cost proportional to unrelated holes or reserve frames. Best fit by length is the natural lower-bound query for this index and preserves every required contiguity and in-place growth guarantee without implicit allocation or a variable-size side table.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1192, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

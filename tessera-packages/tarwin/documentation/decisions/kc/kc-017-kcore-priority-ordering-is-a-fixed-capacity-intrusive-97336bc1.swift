import DocKit

/// DocKit conversion of `KC-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-017 — kcore priority ordering is a fixed-capacity intrusive binary min-heap over caller-owned…", path: "tarwin/decisions/kc/kc-017-kcore-priority-ordering-is-a-fixed-capacity-intrusive-97336bc1")
enum DecisionKC017KcorePriorityOrderingIsAFixed97336BC1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        kcore priority ordering is a fixed-capacity intrusive binary min-heap over caller-owned node and index storage. Each node embeds its exact reverse position, making cancellation and single-priority repair O(log count); duplicate priorities are valid but unstable. Batch priority changes are ordered only through an explicit O(count) rebuild, and the diagnostic validator checks forward/reverse index correspondence plus heap ordering without allocation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.2 requires non-allocating kernel collections, while timer coalescing and scheduling need duplicate deadlines/priorities, arbitrary cancellation and reprioritization. A unique-key AVL tree cannot represent equal deadlines without inventing a wider composite key, and an array-only heap cannot cancel an arbitrary node in logarithmic time. Caller-owned exact index storage preserves fixed-capacity ownership and makes the linear rebuild cost explicit rather than hiding it in ordinary operations.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1513, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

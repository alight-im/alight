import DocKit

/// DocKit conversion of `TS-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-054 — Wait-propagation edge storage is compacted and sorted by owner inside the caller-supplied fixed array.", path: "tarwin/decisions/ts/ts-054-wait-propagation-edge-storage-is-compacted-and-sorted-888fd054")
enum DecisionTS054WaitPropagationEdgeStorageIsCompacted888FD054 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Wait-propagation edge storage is compacted and sorted by owner inside the caller-supplied fixed array. A propagated-class query reverse-floods from the queried owner with binary-search owner lookup and marks its bounded queue in the edge records themselves, so cost follows the donation subgraph that reaches the query rather than cubically rescanning the whole table; edge insertion/removal restores the sorted-compact index before releasing the scheduler propagation lock.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.2 requires transitive temporary QoS propagation but does not fix graph storage. The kernel cannot allocate a reverse index or recursive cursor in the scheduler path, and the previous source-walk design made one query cubic in the maximum thread count. Sorted fixed records are the smallest allocation-free index consistent with exact fan-in, cycles and bounded storage.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1182, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `KC-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-013 — kcore integer-keyed associative lookup is a fixed-capacity intrusive chained hash…", path: "tarwin/decisions/kc/kc-013-kcore-integer-keyed-associative-lookup-is-a-fixed-248fefd8")
enum DecisionKC013KcoreIntegerKeyedAssociativeLookupIs248FEFD8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        kcore integer-keyed associative lookup is a fixed-capacity intrusive chained hash table: caller-owned node and bucket storage, a power-of-two bucket count, unique keys copied into the intrusive link at insertion, no implicit allocation/rehashing, and lookup/removal confined to one bucket chain. Keys are distributed by a full-width splitmix64 avalanche mix after XOR with kernel-private boot/domain entropy; the seed is not a MAC and collision resistance still comes from choosing enough fixed buckets. External serialization is the caller's lock-domain responsibility.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.2 requires non-allocating kernel collections, while several kernel indexes otherwise invent private chained-bucket layouts or use unmixed low bits. A copied link key prevents mutable payload fields from changing bucket membership, power-of-two masking removes division from the hot path, and the seed narrows externally influenced collision targeting without pretending a fast hash distributor is cryptographic.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1498, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `MM-126` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-126 — User address-space range operations carry serialized hit marks in their fixed mapping…", path: "tarwin/decisions/mm/mm-126-user-address-space-range-operations-carry-serialized-hit-3863cc0e")
enum DecisionMM126UserAddressSpaceRangeOperationsCarry3863CC0E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        User address-space range operations carry serialized hit marks in their fixed mapping records and count reservation-split capacity in two passes. Coverage is proved by summing non-overlapping intersection bytes; no range operation allocates or sorts a temporary slot array.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.2 requires kernel collections and operations to avoid implicit allocation, while §13.4 requires exact range unmap/protect semantics. The fixed metadata record already belongs to the operation's serialized address space, so a transient mark is the smallest caller-owned storage; because mappings cannot overlap, equality of covered bytes with the requested length is exact contiguous-coverage evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1057, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

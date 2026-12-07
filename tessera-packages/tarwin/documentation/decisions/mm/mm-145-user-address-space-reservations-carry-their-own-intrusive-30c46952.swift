import DocKit

/// DocKit conversion of `MM-145` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-145 — User address-space reservations carry their own intrusive base-address AVL tree and…", path: "tarwin/decisions/mm/mm-145-user-address-space-reservations-carry-their-own-intrusive-30c46952")
enum DecisionMM145UserAddressSpaceReservationsCarryTheir30C46952 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        User address-space reservations carry their own intrusive base-address AVL tree and free list in `UserAddressSpaceIndex`, separate from the mapping tree. Containment and overlap use predecessor/lower-bound proofs; release of a range trims edge nodes, removes covered nodes in ascending order and rekeys at most one partial tail. Dynamic placement skips only reservation extents that actually block the candidate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13 fixed-address reservations are part of every user mapping-placement decision, so scanning all reservation records would make unrelated reservation history a cost of mapping, placement and queries. The records are already non-overlapping ordered extents, making the same fixed AVL representation as mappings exact; caller-owned index storage preserves §8.2's no-implicit-allocation rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1234, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

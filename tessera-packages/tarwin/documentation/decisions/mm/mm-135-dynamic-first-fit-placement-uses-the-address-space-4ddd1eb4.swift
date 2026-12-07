import DocKit

/// DocKit conversion of `MM-135` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-135 — Dynamic first-fit placement uses the address-space AVL to find the furthest guarded…", path: "tarwin/decisions/mm/mm-135-dynamic-first-fit-placement-uses-the-address-space-4ddd1eb4")
enum DecisionMM135DynamicFirstFitPlacementUsesThe4DDD1EB4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Dynamic first-fit placement uses the address-space AVL to find the furthest guarded mapping extent overlapping each candidate and skips directly past it; reservations remain separate fixed policy records. A candidate scan therefore visits only index nodes on the path to its blockers, never every unrelated mapping slot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.4 requires dynamic placement around mappings and guards, while Tarwin's performance rule forbids placement cost proportional to unrelated mappings. Because guarded mapping extents never overlap, their base ordering is also their interval ordering, so the same AVL index can prune placement without a second allocation or parallel tree.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1066, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `MM-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-061 — Shared slices are flattened per-entry write-through aliases to ultimate backing entries.", path: "tarwin/decisions/mm/mm-061-shared-slices-are-flattened-per-entry-write-through-8df6ed73")
enum DecisionMM061SharedSlicesAreFlattenedPerEntry8DF6ED73 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Shared slices are flattened per-entry write-through aliases to ultimate backing entries. Alias entries own no backing references; the target object's slice-reference count blocks finalization, resize shrinking cannot remove an aliased target page, and read/write/fault/commit/decommit/tag/access paths resolve to the target entry. DMA pins are counted per view entry while the frame or lease total gates destructive operations, clones of shared slices snapshot the backing entry, and slice bindings inherit the parent's NoCommit contract.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Shared is a window onto the same parent bytes, not a snapshot. Flattening keeps nested windows valid after intermediate slices die and makes copy-on-write retargeting visible through every alias; per-view pin ownership prevents one handle from releasing another handle's wired memory while still accounting for the shared backing exactly once.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 723, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

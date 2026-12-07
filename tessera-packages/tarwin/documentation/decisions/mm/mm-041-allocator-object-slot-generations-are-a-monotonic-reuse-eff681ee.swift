import DocKit

/// DocKit conversion of `MM-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-041 — Allocator object-slot generations are a monotonic reuse watermark: clearing metadata…", path: "tarwin/decisions/mm/mm-041-allocator-object-slot-generations-are-a-monotonic-reuse-eff681ee")
enum DecisionMM041AllocatorObjectSlotGenerationsAreAEFF681EE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Allocator object-slot generations are a monotonic reuse watermark: clearing metadata preserves the last generation, allocation increments it once, and `.max` retires the slot rather than wrapping. The final strong release validates exact live backing ownership before zeroing the strong count or running the destroy policy.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.1 weak references must not resurrect a dead object, but fixed metadata slots are reused. Resetting generation on clear makes the first replacement object generation-identical to the dead one; backing validation before destruction is required for the same half-destruction reason as MM-040.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 632, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

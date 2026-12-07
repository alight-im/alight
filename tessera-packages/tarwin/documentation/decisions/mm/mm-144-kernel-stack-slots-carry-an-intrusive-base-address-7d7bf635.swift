import DocKit

/// DocKit conversion of `MM-144` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-144 — Kernel stack slots carry an intrusive base-address AVL tree while active or retiring…", path: "tarwin/decisions/mm/mm-144-kernel-stack-slots-carry-an-intrusive-base-address-7d7bf635")
enum DecisionMM144KernelStackSlotsCarryAnIntrusive7D7BF635 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel stack slots carry an intrusive base-address AVL tree while active or retiring, an exact-owner hash chain for owner lookup, and an intrusive empty-slot list. Overlap admission checks only the predecessor and successor search paths because occupied extents are non-overlapping and ordered. Bucket heads survive slot-state transitions in fixed metadata, and live count is maintained incrementally.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.3 requires guarded kernel stack extents whose backing cannot be reused before shootdown completion, while Tarwin's performance rule forbids installation, owner lookup, overlap validation or reporting cost proportional to unrelated threads. §8.2 forbids implicit allocation, so tree, hash and free-list links live in caller-owned slots. The non-overlap invariant makes predecessor/successor inspection a complete overlap proof rather than a heuristic.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1233, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

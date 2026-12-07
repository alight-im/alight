import DocKit

/// DocKit conversion of `MM-142` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-142 — Large-object slots carry intrusive exact-match hash chains for reusable type/layout…", path: "tarwin/decisions/mm/mm-142-large-object-slots-carry-intrusive-exact-match-hash-4d6969e5")
enum DecisionMM142LargeObjectSlotsCarryIntrusiveExact4D6969E5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Large-object slots carry intrusive exact-match hash chains for reusable type/layout keys and active payload displacements, with bucket heads stored in the fixed slot records themselves. Never-used slots and non-MTE quarantine members are intrusive lists; quarantine batching and completion walk only members of that batch, and a slot joins the reuse index only when it becomes legally reusable.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.2/§14.4 require type-isolated individually guarded large allocations, while Tarwin's performance rule forbids allocation, ownership validation or quarantine work proportional to unrelated large objects. §8.2 forbids implicit allocation, so the index nodes and bucket storage must live in the fixed caller-owned metadata rather than a side table. Exact keys preserve type isolation; hash collisions are inspected but unrelated slots are never scanned wholesale.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1231, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

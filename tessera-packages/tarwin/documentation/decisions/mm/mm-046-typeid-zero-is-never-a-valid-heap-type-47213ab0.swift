import DocKit

/// DocKit conversion of `MM-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-046 — Typeid zero is never a valid heap type: zone provisioning and direct zone allocation…", path: "tarwin/decisions/mm/mm-046-typeid-zero-is-never-a-valid-heap-type-47213ab0")
enum DecisionMM046TypeidZeroIsNeverAValid47213AB0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Typeid zero is never a valid heap type: zone provisioning and direct zone allocation fail closed on zero, matching the object table, per-CPU cache and type-bucket derivation, which all treat zero as empty/invalid.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.2 keys zones by type bucket derived from the typeid. Every other allocator layer rejects zero, so admitting type-zero slabs at the zone layer would create allocations no entry point can account for or cache.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 637, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

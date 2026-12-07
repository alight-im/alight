import DocKit

/// DocKit conversion of `MM-150` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-150 — Shared-memory windows carry intrusive doubly linked cache-policy domain membership in…", path: "tarwin/decisions/mm/mm-150-shared-memory-windows-carry-intrusive-doubly-linked-cache-6d06b9f5")
enum DecisionMM150SharedMemoryWindowsCarryIntrusiveDoubly6D06B9F5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Shared-memory windows carry intrusive doubly linked cache-policy domain membership in their fixed object records, with the domain head in the ultimate backing owner's record. Shared-slice creation links the flattened owner once, destruction unlinks the member, and cache-policy validation/update walks only the owner plus live members while publishing that visit count as conformance evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.3 requires cache-policy changes to apply consistently to shared backing, while Tarwin's performance rule forbids the operation from scanning unrelated objects or views. §8.2 forbids implicit allocation, so membership lives in caller-owned object records rather than a side table. Flattened shared slices give each window one immutable owner, and the owner's object-lifetime reference makes that exact representation sufficient.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1239, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

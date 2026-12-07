import DocKit

/// DocKit conversion of `MM-086` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-086 — Sealing a Shared slice protects exactly its backing pages from writes through the…", path: "tarwin/decisions/mm/mm-086-sealing-a-shared-slice-protects-exactly-its-backing-c599e6f9")
enum DecisionMM086SealingASharedSliceProtectsExactlyC599E6F9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sealing a Shared slice protects exactly its backing pages from writes through the parent or any other shared view. Overlapping sealed windows each retain that protection until their objects retire; unrelated parent pages and independent copy-on-write snapshots remain writable. Volatile reclaim skips protected pages, and protection changes validate only the requested mapping intersection.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A shared window's sealed contents must not change through another alias, but the window does not own unrelated parent pages or private snapshots. Per-page lifetime references preserve both guarantees without unnecessarily sealing the entire parent.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 806, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `MM-091` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-091 — Memory.decommit requires the mapping's retained Write authority before changing its…", path: "tarwin/decisions/mm/mm-091-memory-decommit-requires-the-mapping-s-retained-write-2003015b")
enum DecisionMM091MemoryDecommitRequiresTheMappingS2003015B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Memory.decommit` requires the mapping's retained Write authority before changing its backing, regardless of the current page protection. Private mappings retain authority over their own copy even when the source handle has no Write right.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Decommit makes the backing read as zero, so allowing it through a read-only shared grant would modify an object without Write authority. Private copies do not modify the source object.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 811, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

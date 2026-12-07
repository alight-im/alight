import DocKit

/// DocKit conversion of `MM-204` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-204 — UserPageTable keeps no count or record per table page.", path: "tarwin/decisions/mm/mm-204-userpagetable-keeps-no-count-or-record-per-table-5591cbfa")
enum DecisionMM204UserpagetableKeepsNoCountOrRecord5591CBFA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `UserPageTable` keeps no count or record per table page. Removing a range detaches every table the range covers whole and scans only the boundary tables to find those it emptied; publishing a page that is already mapped exactly so is a no-op, and publishing anything else over a large page splits it. Table pages are counted and charged to the process (section 13.13).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The cost of an edit is the depth of the table plus the pages edited, independent of how much else is mapped (`userPageTableEditsStayBoundedAtScale`), with no side table to keep consistent with the tables themselves.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1713, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

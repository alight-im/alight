import DocKit

/// DocKit conversion of `MM-101` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-101 — When volatile reclaim loses private file-clone data, it preflights the whole object and…", path: "tarwin/decisions/mm/mm-101-when-volatile-reclaim-loses-private-file-clone-data-5c4c1124")
enum DecisionMM101WhenVolatileReclaimLosesPrivateFile5C4C1124 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        When volatile reclaim loses private file-clone data, it preflights the whole object and converts every page, including file holes and leases, to private zero backing. Reclaiming only file-cache leases continues to report survival.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The lock result describes the entire object: a false result promises zero contents even for untouched file pages. Sealed or pinned pages and unavailable pager release must block whole-object loss before any page is changed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 821, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

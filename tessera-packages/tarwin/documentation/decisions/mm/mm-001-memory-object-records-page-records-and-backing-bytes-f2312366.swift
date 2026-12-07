import DocKit

/// DocKit conversion of `MM-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-001 — Memory-object records, page records and backing bytes are bounded caller-owned storage.", path: "tarwin/decisions/mm/mm-001-memory-object-records-page-records-and-backing-bytes-f2312366")
enum DecisionMM001MemoryObjectRecordsPageRecordsAndF2312366 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Memory-object records, page records and backing bytes are bounded caller-owned storage. Clones are refused for physical and physically contiguous objects because copy-on-write cannot preserve their backing identity.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Object metadata must never become payload-carrying or heap-allocated behind a caller's back.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 590, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

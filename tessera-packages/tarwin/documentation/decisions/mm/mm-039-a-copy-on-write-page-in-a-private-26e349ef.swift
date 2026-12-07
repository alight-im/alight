import DocKit

/// DocKit conversion of `MM-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-039 — A copy-on-write page in a private file mapping becomes anonymous private data at the instant of the copy.", path: "tarwin/decisions/mm/mm-039-a-copy-on-write-page-in-a-private-26e349ef")
enum DecisionMM039ACopyOnWritePageIn26E349EF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A copy-on-write page in a private file mapping becomes anonymous private data at the instant of the copy. Compression and swap preserve only that private frame and its tags; they carry no file lease or file-backing metadata, and restoration never consults the pager for the modified page. Unmodified holes in the same clone still resolve through the file mapping.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.3 defines clones as private file mappings. Once private content diverges, the file cannot be backing for that page: treating it as file-backed would either discard the modification or write private data into the shared cache. Per-entry backing state is the narrow composition that preserves both modified pages and unmodified file holes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 630, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `MM-105` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-105 — Copy-on-write slices retain compressed and swapped references through the owning composition.", path: "tarwin/decisions/mm/mm-105-copy-on-write-slices-retain-compressed-and-swapped-e38a1952")
enum DecisionMM105CopyOnWriteSlicesRetainCompressedE38A1952 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Copy-on-write slices retain compressed and swapped references through the owning composition. Private file windows retain the absolute file offset of their first page, including through nested and shared-window slices; read-ahead skips explicitly zeroed pages.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Slice creation must preserve backing ownership without forcing residency, and later pager faults must read the requested file window rather than the beginning of the file. Explicitly zeroed pages no longer name file content.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 824, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

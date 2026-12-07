import DocKit

/// DocKit conversion of `MM-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-059 — Copy-on-write slices are windowed clones: sliceCopyOnWrite aliases the parent's page…", path: "tarwin/decisions/mm/mm-059-copy-on-write-slices-are-windowed-clones-slicecopyonwrite-cb4e9f53")
enum DecisionMM059CopyOnWriteSlicesAreWindowedCB4E9F53 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Copy-on-write slices are windowed clones: sliceCopyOnWrite aliases the parent's page window under exactly the full-clone copy-on-write discipline, partial windows of file-backed objects are rejected because the pager faults holes at object-relative offsets with no base file offset in the record, and Shared-window slices stay Unsupported because they alias without copy-on-write, which the write path never silently performs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A windowed slice is a snapshot of a range, and the existing clone machinery already implements snapshot aliasing with exact retain/rollback discipline; extending it with offset/index arithmetic reuses that proof rather than building a second aliasing mechanism. Shared slices need per-entry write-through aliasing, a different mechanism that this record deliberately does not fake.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 650, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

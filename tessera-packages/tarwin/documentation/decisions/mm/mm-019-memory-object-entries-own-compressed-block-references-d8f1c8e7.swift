import DocKit

/// DocKit conversion of `MM-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-019 — Memory-object entries own compressed-block references independently of resident frame references.", path: "tarwin/decisions/mm/mm-019-memory-object-entries-own-compressed-block-references-d8f1c8e7")
enum DecisionMM019MemoryObjectEntriesOwnCompressedBlockD8F1C8E7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Memory-object entries own compressed-block references independently of resident frame references. Pool-aware clone, destroy, decommit, resize, volatile-discard, read, write, and pin operations retain, resolve, or drop those references explicitly; legacy entry points reject compressed pages rather than leaking or zeroing them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Compression is an internal representation of committed anonymous data, not a demand-zero hole. Explicit ownership keeps copy-on-write clones safe while preserving atomic validation and avoiding hidden allocation inside fixed memory-object storage.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 610, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

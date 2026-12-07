import DocKit

/// DocKit conversion of `MM-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-037 — File-backed DMA pins require writable backing because DMA may write.", path: "tarwin/decisions/mm/mm-037-file-backed-dma-pins-require-writable-backing-because-caaf3124")
enum DecisionMM037FileBackedDmaPinsRequireWritableCAAF3124 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        File-backed DMA pins require writable backing because DMA may write. A shared file page pins its pager writable lease and remains conservatively dirty after the first pin; a private file mapping copy-on-writes into anonymous memory before pinning. File-lease pin counts are per object entry, block clone and lifecycle release while nonzero, and are not transferred by cloning.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.3 includes pin among memory-object operations, but a read cache lease cannot be DMA backing without violating writer exclusion or losing dirty writeback. Writable restoration is the conservative composition that follows the pager lease rules; conservative dirtying is necessary because device writes are invisible to the kernel copy paths.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 628, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

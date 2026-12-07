import DocKit

/// DocKit conversion of `RC-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-010 — One write-out batch is the smaller of the pages the pass owes and the free slots there…", path: "tarwin/decisions/rc/rc-010-one-write-out-batch-is-the-smaller-of-b6aa0674")
enum DecisionRC010OneWriteOutBatchIsTheB6AA0674 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        One write-out batch is the smaller of the pages the pass owes and the free slots there are, capped at one segment's frames (`swapBatchSize`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.7 speaks of the pool's coldest segments as the unit of write-out; larger batches would hold the memory lock through multiple segments' worth of encryption while faults wait.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2948, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

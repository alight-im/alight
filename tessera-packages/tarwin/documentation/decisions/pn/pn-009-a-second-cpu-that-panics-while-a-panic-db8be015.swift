import DocKit

/// DocKit conversion of `PN-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-009 — A second CPU that panics while a panic is in progress captures itself, counts as…", path: "tarwin/decisions/pn/pn-009-a-second-cpu-that-panics-while-a-panic-db8be015")
enum DecisionPN009ASecondCpuThatPanicsWhileDB8BE015 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A second CPU that panics while a panic is in progress captures itself, counts as stopped and halts; the record carries the first cause.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Two CPUs often fail from one corruption. The first failure is the root; one owner keeps the sequence single-threaded.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2773, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `EX-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-010 — Thread.current returns one cached process-local borrowed name per attached calling thread.", path: "tarwin/decisions/ex/ex-010-thread-current-returns-one-cached-process-local-borrowed-a08f22d3")
enum DecisionEX010ThreadCurrentReturnsOneCachedProcessA08F22D3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Thread.current` returns one cached process-local borrowed name per attached calling thread. User close and replace cannot invalidate that name while the process table lives; they fail as though no mutable handle exists, while process teardown still drains it with the table.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera section 7.3 explicitly makes the self-thread handle never-closed but publishes no distinct close error. Reusing the existing InvalidHandle failure avoids inventing an error or a second handle namespace while preserving generation safety.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 676, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

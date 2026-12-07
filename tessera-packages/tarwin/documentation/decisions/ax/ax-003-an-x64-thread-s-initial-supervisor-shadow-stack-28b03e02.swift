import DocKit

/// DocKit conversion of `AX-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-003 — An x64 thread's initial supervisor shadow stack ends in one restore-token slot whose…", path: "tarwin/decisions/ax/ax-003-an-x64-thread-s-initial-supervisor-shadow-stack-28b03e02")
enum DecisionAX003AnX64ThreadSInitialSupervisor28B03E02 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An x64 thread's initial supervisor shadow stack ends in one restore-token slot whose value is `token_address + 8 | 1`. Context switch uses the architected `RSTORSSP`/`SAVEPREVSSP` adjacency and stores the outgoing thread's next token address in its machine context.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Intel CET does not provide a writable SSP MSR for arbitrary supervisor context switching. The restore-token handoff is the architected mechanism; keeping CF between the two instructions preserves the required alignment-hole protocol.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1311, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

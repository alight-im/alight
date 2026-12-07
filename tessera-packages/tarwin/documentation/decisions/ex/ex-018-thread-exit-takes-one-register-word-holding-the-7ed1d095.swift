import DocKit

/// DocKit conversion of `EX-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-018 — Thread.exit takes one register word holding the exit code as an Int64 bit pattern…", path: "tarwin/decisions/ex/ex-018-thread-exit-takes-one-register-word-holding-the-7ed1d095")
enum DecisionEX018ThreadExitTakesOneRegisterWord7ED1D095 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Thread.exit` takes one register word holding the exit code as an Int64 bit pattern; being noreturn, its only error is the wire shape. `Crash.setReporter` requires Write on the donated channel end: the kernel writes reports into that end and the process reads them at the peer it retained.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Neither call states a wire shape or handle rights; the rights choice follows the channel direction semantics, since writes into an end are read at its peer.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 700, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

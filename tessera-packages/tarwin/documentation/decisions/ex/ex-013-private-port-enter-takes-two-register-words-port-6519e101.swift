import DocKit

/// DocKit conversion of `EX-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-013 — Private Port.enter takes two register words (port handle, deadline) and returns only a…", path: "tarwin/decisions/ex/ex-013-private-port-enter-takes-two-register-words-port-6519e101")
enum DecisionEX013PrivatePortEnterTakesTwoRegister6519E101 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Private `Port.enter` takes two register words (port handle, deadline) and returns only a status: zero when completions are ready or would be after the turn, Timeout, Cancelled or the validation error. It needs no user-memory access: operation records travel through the shared submission ring, never through call arguments.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 10.5 names the call but not its wire shape. Everything it consumes already lives in the ring, so the only inputs are the port and how long to sleep.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 695, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

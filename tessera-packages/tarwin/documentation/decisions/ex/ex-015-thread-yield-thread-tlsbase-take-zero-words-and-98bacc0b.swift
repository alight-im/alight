import DocKit

/// DocKit conversion of `EX-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-015 — Thread.yield/Thread.tlsBase take zero words and Thread.sleep/Thread.setTlsBase take one.", path: "tarwin/decisions/ex/ex-015-thread-yield-thread-tlsbase-take-zero-words-and-98bacc0b")
enum DecisionEX015ThreadYieldThreadTlsbaseTakeZero98BACC0B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Thread.yield`/`Thread.tlsBase` take zero words and `Thread.sleep`/`Thread.setTlsBase` take one. A killed thread's sleep ends as Cancelled (26); the deadline itself is the normal wake, never an error. The TLS base is an uninterpreted register value: the kernel stores it verbatim, including zero and unaligned values, because only the runtime knows what it may point at.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec defines the four calls but no error surface for any of them; cancellation follows the wait-family convention and validation is limited to the wire shape.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 697, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

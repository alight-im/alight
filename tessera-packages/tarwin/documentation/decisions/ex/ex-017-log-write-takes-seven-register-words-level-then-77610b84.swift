import DocKit

/// DocKit conversion of `EX-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-017 — Log.write takes seven register words: level, then pointer/length pairs for subsystem, category and message.", path: "tarwin/decisions/ex/ex-017-log-write-takes-seven-register-words-level-then-77610b84")
enum DecisionEX017LogWriteTakesSevenRegisterWords77610B84 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Log.write` takes seven register words: level, then pointer/length pairs for subsystem, category and message. Empty fields are accepted everywhere; the size caps (64, 64, 4096) are inclusive maxima. Appending never fails because a full ring drops its oldest record, so the only errors are wire validation and user-memory faults.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec fixes the caps but not the wire shape or the empty-field cases; seven words fit the register-plus-tail calling convention, and nothing in the spec makes an empty field illegal.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 699, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

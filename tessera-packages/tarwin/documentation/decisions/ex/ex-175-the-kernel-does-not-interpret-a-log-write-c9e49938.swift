import DocKit

/// DocKit conversion of `EX-175` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-175 — The kernel does not interpret a Log.write record: privacy redaction of the persisted…", path: "tarwin/decisions/ex/ex-175-the-kernel-does-not-interpret-a-log-write-c9e49938")
enum DecisionEX175TheKernelDoesNotInterpretAC9E49938 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel does not interpret a `Log.write` record: privacy redaction of the persisted log and the "crash-report-style capture" of a Fault entry (LibTessera 20.1) are the logger service's, which reads the level, process and thread from the record. The logger is woken through `DiagnosticsMachine.wakeLogReader` only when it has stored 1 in the directory's waiting word before sleeping; the kernel clears the word, so a burst of records makes one wake. The trace region has the same word and `wakeTraceReader`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The capture needs debug rights over the writing process, which a service holds and the call path does not; an unconditional wake per record would cost a scheduler call on every write.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 965, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

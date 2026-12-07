import DocKit

/// DocKit conversion of `EX-170` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-170 — The crash report is written at the end of an unhandled route (section 11.4 rule 3) by…", path: "tarwin/decisions/ex/ex-170-the-crash-report-is-written-at-the-end-4b7cf7a6")
enum DecisionEX170TheCrashReportIsWrittenAt4B7CF7A6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The crash report is written at the end of an unhandled route (section 11.4 rule 3) by `ExceptionMachine.sendCrashReport(_:to:)`, called by the faulting thread with no lock held, after every lane has passed the exception on and before `recordCrash` and before the process is told to terminate. Only the faulting thread's own process's reporter is written. A channel that cannot take the report (closed peer, full queue) does not hold the crash back: the system crash handler still records it and the process still ends.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Rule 3 says the kernel writes the report "to the registered reporter channel" and then terminates; a report that a handler resumed is not a crash. Writing before termination lets the report's reader still inspect the process through the handles it holds, and a reporter that could block the crash would let a process keep a faulted thread alive.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 960, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

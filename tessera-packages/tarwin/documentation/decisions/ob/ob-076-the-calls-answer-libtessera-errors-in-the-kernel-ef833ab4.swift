import DocKit

/// DocKit conversion of `OB-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-076 — The calls answer LibTessera errors in the kernel subsystem: invalidArgument for a scope…", path: "tarwin/decisions/ob/ob-076-the-calls-answer-libtessera-errors-in-the-kernel-ef833ab4")
enum DecisionOB076TheCallsAnswerLibtesseraErrorsInEF833AB4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The calls answer LibTessera errors in the kernel subsystem: `invalidArgument` for a scope outside 1 to 3, a selection word OB-050 does not allow or a wrong argument count; `invalidHandle`, `wrongType` and `accessDenied` from handle resolution; `accessDenied` also for a caller that is not the creator and for a thread or process session asked to count the kernel; `badState` for a start of a started session or a stop of a stopped one; `limit` when the session pool, the caller's handle table or the counters' table (OB-051) has no room; `busy` when another call is working on the same session. One call at a time works on a session, and a second is refused rather than made to wait.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3 defines no error set. A stop may be inside a remote call to every CPU (OB-051) with interrupts masked, so a second caller spinning for the session could deadlock against that call; refusing it is the only wait-free answer, and a correct profiler does not race its own session.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 466, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

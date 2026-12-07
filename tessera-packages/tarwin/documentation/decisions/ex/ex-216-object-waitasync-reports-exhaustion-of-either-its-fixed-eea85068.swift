import DocKit

/// DocKit conversion of `EX-216` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-216 — Object.waitAsync reports exhaustion of either its fixed observer storage or the…", path: "tarwin/decisions/ex/ex-216-object-waitasync-reports-exhaustion-of-either-its-fixed-eea85068")
enum DecisionEX216ObjectWaitasyncReportsExhaustionOfEitherEEA85068 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Object.waitAsync` reports exhaustion of either its fixed observer storage or the destination port's completion reservation as `OutOfMemory` (30), synchronously and in a signal-wait completion submitted through a port ring. `TooManyHandles` (33) is reserved for handle-namespace capacity and is never an observer or completion-storage result.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        EX-155 already chose `OutOfMemory` for these fixed kernel-memory reservations, but the observer provider and ring interpreter still carried EX-019's older limit code. The two submission paths are one logical operation with one refusal contract; using the handle-capacity error made user-mode retry and diagnostics treat kernel memory exhaustion as a process-handle condition. Tests: `ObserverSpaceTests.testThePoolsAreBoundedAndReused` and `RingExecutionTests.testSignalCapacityRefusalCompletesOutOfMemory`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3128, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

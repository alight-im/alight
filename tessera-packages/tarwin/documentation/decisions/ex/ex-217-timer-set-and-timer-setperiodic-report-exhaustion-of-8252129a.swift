import DocKit

/// DocKit conversion of `EX-217` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-217 — Timer.set and Timer.setPeriodic report exhaustion of the destination port's fixed…", path: "tarwin/decisions/ex/ex-217-timer-set-and-timer-setperiodic-report-exhaustion-of-8252129a")
enum DecisionEX217TimerSetAndTimerSetperiodicReport8252129A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Timer.set` and `Timer.setPeriodic` report exhaustion of the destination port's fixed completion reservation as `OutOfMemory` (30), synchronously and in a timer submission completed by a port ring. `TooManyHandles` (33) is reserved for handle-namespace capacity and is never a timer-completion-storage result; a ring backend's busy answer still leaves the record for a later turn rather than completing it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A timer arming reserves its completion before it is published precisely so a later fire never needs storage. That reservation is fixed kernel memory of the port, as in EX-216, not a name in the caller's handle table; reporting handle-capacity exhaustion made user-mode retry and diagnostics treat kernel memory pressure as a process-handle condition. The synchronous and ring submissions are one logical operation with one refusal contract. Tests: `TimerTests.testPortCapacityAndTableLimits` and `RingExecutionTests.testTimerCapacityRefusalCompletesOutOfMemory`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3134, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

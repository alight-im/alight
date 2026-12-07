import DocKit

/// DocKit conversion of `EX-143` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-143 — KernelObjectSpace.expire(_:machine:) ends a sleep by its ticket with TimedOut in…", path: "tarwin/decisions/ex/ex-143-kernelobjectspace-expire-machine-ends-a-sleep-by-its-a20efc29")
enum DecisionEX143KernelobjectspaceExpireMachineEndsASleepA20EFC29 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelObjectSpace.expire(_:machine:)` ends a sleep by its ticket with `TimedOut` in whichever wait table issued it, and `KernelObjectSpace.interrupt(slot:machine:)` ends the sleep a thread slot is in with `Cancelled`. The space records each slot's latest ticket when the wait is queued. `CallMachine.stop` marks the thread under the scheduler's lock and then interrupts its slot; `CallMachine.park` reads the mark before switching away and interrupts its own sleep.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.5 stops a killed or exiting thread at its return to user mode, which a thread asleep in `Sync.wait`, `Object.wait` or `Thread.sleep` never reached: nothing could wake it. Mark-then-interrupt on one side and queue-then-check on the other means one of the two always ends the sleep. A stale ticket ends nothing (SY-021), so a late timer or stop cannot touch the thread's next wait.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 933, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

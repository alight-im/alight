import DocKit

/// DocKit conversion of `AH-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-011 — The scheduler's machine boundary is HostedSchedulerMachine, with the member shapes of…", path: "tarwin/decisions/ah/ah-011-the-scheduler-s-machine-boundary-is-hostedschedulermachine-f1574ad1")
enum DecisionAH011TheSchedulerSMachineBoundaryIsF1574AD1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The scheduler's machine boundary is `HostedSchedulerMachine`, with the member shapes of `SchedulerMachine` and no import of the scheduler. A thread's frame holds its ordinary floating-point and vector registers (a hosted register file, never the host thread's own registers), its lazy-unit switch mask and unit state, and optionally the `HostedMachineContext` it continues on. Frames live in one machine-wide table keyed by thread identity, so the switch mask and state follow a thread to whichever CPU restores it. A refused operation (wrong thread, frame loaded on another CPU, kernel floating-point frame misuse, unpaired accounting hook) changes nothing and is counted (`frameFaultCount`, `lastFrameFault`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.10 makes the eager state part of the machine frame and the lazy mask part of the thread; the spec is silent on a hosted frame. A register file of its own is the only form in which a test can prove that a switch carries user state and that kernel floating-point use never reaches it. Counting refusals instead of trapping keeps a scheduler bug observable in a host test.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2019, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

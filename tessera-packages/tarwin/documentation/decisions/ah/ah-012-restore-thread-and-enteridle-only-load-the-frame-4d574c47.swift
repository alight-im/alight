import DocKit

/// DocKit conversion of `AH-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-012 — restore(thread:) and enterIdle only load the frame and select the context the CPU…", path: "tarwin/decisions/ah/ah-012-restore-thread-and-enteridle-only-load-the-frame-4d574c47")
enum DecisionAH012RestoreThreadAndEnteridleOnlyLoad4D574C47 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `restore(thread:)` and `enterIdle` only load the frame and select the context the CPU continues on; the stack changes in `HostedMachine.completeSwitch()`, which the kernel entry glue calls after the scheduler has finished its switch. A thread saved on one CPU and restored on another before the first CPU has left its context is waited for there, not refused. A context whose entry returns ends its thread with `retireLoadedThread()`, which returns the CPU's idle context. A CPU that runs threads with contexts of their own binds an idle context (`bindIdleContext`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The scheduler's switch is straight-line code: it saves, restores and then opens the incoming thread's accounting run on the outgoing stack, as on hardware where the stack changes at the return from the kernel entry. A restore that parked the caller would run those later steps only when the outgoing thread is next resumed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2020, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

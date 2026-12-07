import DocKit

/// DocKit conversion of `EX-137` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-137 — CallMachine gains kick(process:), stop(thread:of:), exitCurrentThread(code:) and…", path: "tarwin/decisions/ex/ex-137-callmachine-gains-kick-process-stop-thread-of-e6d789ac")
enum DecisionEX137CallmachineGainsKickProcessStopThreadE6D789AC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `CallMachine` gains `kick(process:)`, `stop(thread:of:)`, `exitCurrentThread(code:)` and `terminated(process:)` (the memory package releases the address space there), and `lastHandleClosed` and `cpuSlot` are `@AnyContext`. Kick and stop only queue: they run under the process and tree locks. The scheduler reports a stopped thread with `KernelTaskSpace.threadStopped` and asks `gate` before a thread returns to user mode; the kernel ends a process itself with `terminate`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The scheduler and the context switch are another package's; this is the boundary section 11.5 needs from them (stop each thread at its next return to user mode, then clean up when the last has stopped). A terminated process's table is drained under a spinlock, so the notice that the last handle to another package's object closed cannot sleep.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 927, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

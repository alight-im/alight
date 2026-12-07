import DocKit

/// DocKit conversion of `EX-173` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-173 — Debug.break with a debugger attached delivers a breakpoint exception message whose…", path: "tarwin/decisions/ex/ex-173-debug-break-with-a-debugger-attached-delivers-a-96a4b582")
enum DecisionEX173DebugBreakWithADebuggerAttached96A4B582 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Debug.break` with a debugger attached delivers a `breakpoint` exception message whose faulting address, registers and backtrace are the calling thread's user state at the call (`DebugBreakMachine.withCallerState`), to the thread's handler and then the process's, and sleeps on each offer exactly as `raise` does (the two share `KernelTaskContext.deliver`). The route stops after the process's lane: when both handlers answer "unhandled", detach while the thread waits, or cannot take the message, the call returns and the thread goes on. No crash is recorded and the process is never terminated by a break. "Terminate" from the handler stops the thread at its return to user mode. The call always succeeds.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera 20.2 makes the break a no-op without a debugger, so a debugger that leaves between the check and the trap must not turn the call into a crash; a breakpoint instruction would follow the whole route and end the process.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 963, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

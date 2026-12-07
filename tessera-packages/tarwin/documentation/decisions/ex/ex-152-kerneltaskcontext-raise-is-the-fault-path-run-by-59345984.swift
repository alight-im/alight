import DocKit

/// DocKit conversion of `EX-152` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-152 — KernelTaskContext.raise(_:) is the fault path, run by the faulting thread when the…", path: "tarwin/decisions/ex/ex-152-kerneltaskcontext-raise-is-the-fault-path-run-by-59345984")
enum DecisionEX152KerneltaskcontextRaiseIsTheFaultPath59345984 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelTaskContext.raise(_:)` is the fault path, run by the faulting thread when the machine is an `ExceptionMachine`. It takes one lane at a time from `ExceptionRouteCursor` under the job-tree lock, releases the lock, and for a lane with a handler opens an exchange (identifier from one counter, never zero, never reused), has `ExceptionMachine.offerException` write the message with that identifier into the handler object, and sleeps in the address wait table with no deadline. `KernelExceptionSpace.answer` ends the sleep when it names the thread, the open exchange and the handler the offer went to; anything else is refused, so a handler decides only the exception it was offered and only once. A lane with no handler, a refused offer, an `unhandled` answer and `handlerClosed(koid:)` (the handler's last handle or its peer closed, which the IPC package reports; the destruction of any object, which `destroyObject` reports itself at the cost of one load while no thread waits) each pass the exception to the next lane. A thread told to stop while it waits (`Thread.kill`, `Process.exit`, a kill of its process or job) leaves the wait as from any other sleep and delivery ends with `threadTerminated`; no crash is recorded, since the process was ended for another cause. `terminateThread` marks the thread as `Thread.kill` does. The exchange is found by thread and by handler through hash chains over one record per wait slot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Rule 1 requires the route to continue "until one resumes or terminates the thread", which makes each offer a wait for an answer; the spec does not say how an answer is matched to a fault or what a vanished handler means. Matching on thread, exchange and handler keeps a late or forged answer from deciding a later fault. Treating a vanished handler as unhandled keeps a thread from waiting for ever on a handler that died.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 942, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

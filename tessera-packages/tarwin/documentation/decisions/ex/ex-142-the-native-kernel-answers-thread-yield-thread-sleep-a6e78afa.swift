import DocKit

/// DocKit conversion of `EX-142` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-142 — The native kernel answers Thread.yield, Thread.sleep, Thread.tlsBase and…", path: "tarwin/decisions/ex/ex-142-the-native-kernel-answers-thread-yield-thread-sleep-a6e78afa")
enum DecisionEX142TheNativeKernelAnswersThreadYieldA6E78AFA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The native kernel answers `Thread.yield`, `Thread.sleep`, `Thread.tlsBase` and `Thread.setTlsBase`: `KernelTaskContext` conforms to `ThreadControlContext` over a `ThreadControlMachine`, a refinement of `CallMachine` with the scheduler's `yield()` and the calling thread's saved thread-pointer register. `Thread.sleep` queues the thread in the address wait table with `AddressQueue.armSleep` and parks it like any wait.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Only the hosted kernel implemented these calls. A refinement keeps every existing `CallMachine` conformer compiling; sleeping through the wait table gives the sleep the same deadline and cancellation paths as `Sync.wait`, with no second timer mechanism.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 932, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

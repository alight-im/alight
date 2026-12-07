import DocKit

/// DocKit conversion of `TS-143` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-143 — KernelScheduler.direct runs the thread states of a synchronous call (park as a…", path: "tarwin/decisions/ts/ts-143-kernelscheduler-direct-runs-the-thread-states-of-a-b22e78e2")
enum DecisionTS143KernelschedulerDirectRunsTheThreadStatesB22E78E2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelScheduler.direct` runs the thread states of a synchronous call (park as a receiver, lend the scheduling context, reply, revoke, withdraw) on the caller's processor with interrupts masked and the scheduler lock released: each operation of `KernelDirectCPU` takes the lock for itself and reads the time under it, ignoring the `now` it is given. When the body left the run queue running another thread the processor switches to it before interrupts come back, with no selection; otherwise the run queue selects. A direct operation is not entered inside another.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 12.5 and 16.4 require the direct switch without a pass through the run queue, and the owner of the call (the IPC service table) takes its own locks inside the body and asks for wait propagation under a channel lock, so the order has to be owner lock, then scheduler lock; holding the scheduler lock across the body would invert it. The shapes are those of the IPC boundary (`DirectSwitchCPU`, `ServiceCallMachine.onCPU`), so the kernel states a conformance.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2480, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

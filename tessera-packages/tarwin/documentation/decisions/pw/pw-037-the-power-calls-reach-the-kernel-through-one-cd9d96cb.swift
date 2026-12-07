import DocKit

/// DocKit conversion of `PW-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-037 — The power calls reach the kernel through one pinned PowerCallState (the wake-lock…", path: "tarwin/decisions/pw/pw-037-the-power-calls-reach-the-kernel-through-one-cd9d96cb")
enum DecisionPW037ThePowerCallsReachTheKernelCD9D96CB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The power calls reach the kernel through one pinned `PowerCallState` (the wake-lock table, the wake alarms, the kernel's mapping of the power page and the host services) and a per-caller `PowerCallBridge` that is the system-call layer's `PowerCallContext`. The state cannot be built until the power page holds its first published sample, and no bridge exists for process zero. Both asynchronous calls return zero in the trap's first result word; a reason that faults for an authorized caller is returned as InvalidArgument through the provider's outcome. If the record cannot be read consistently, the copy to the caller is refused rather than a made-up record written.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §10 and LibTessera §18.2 define the calls but not how the provider's context is bound to the kernel's power state. Refusing to build the state before the first sample makes "`Power.read` before publication" unreachable instead of an error every caller must handle; the calls are `Result<Void, Error>` whose results travel in completions, so the trap itself carries nothing.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1821, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

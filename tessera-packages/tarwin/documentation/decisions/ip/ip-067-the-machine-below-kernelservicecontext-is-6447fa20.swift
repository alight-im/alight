import DocKit

/// DocKit conversion of `IP-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-067 — The machine below KernelServiceContext is ServiceCallMachine: thread (the scheduler's…", path: "tarwin/decisions/ip/ip-067-the-machine-below-kernelservicecontext-is-6447fa20")
enum DecisionIP067TheMachineBelowKernelservicecontextIs6447FA20 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The machine below `KernelServiceContext` is `ServiceCallMachine`: `thread` (the scheduler's identity of the calling thread), `onCPU(deadline:)` (runs a step with preemption off on the caller's CPU with that CPU's scheduler state, performs the switch the step left behind before preemption returns, and comes back when the calling thread runs again, saying whether it was resumed, timed out or cancelled), `withPropagation` (the scheduler's propagation lock and class accessors) and `notifyService(cpu:)`. The kernel also calls `runWork` from the service notification, `expire` from its timer and `withdraw`/`threadExited` for a receiver that times out, is cancelled or exits.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §16.4 says "switches directly" without naming the boundary to the context-switch code, which is architecture code outside this package. The protocol is the smallest set the context needs, so integration is implementing four members.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1797, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `AH-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-008 — A hosted machine context is a host thread parked on its own HostedKernelStack.…", path: "tarwin/decisions/ah/ah-008-a-hosted-machine-context-is-a-host-thread-5441becc")
enum DecisionAH008AHostedMachineContextIsA5441BECC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A hosted machine context is a host thread parked on its own `HostedKernelStack`. `switchContext(to:)` hands the virtual CPU to the target's thread and parks the caller; the interrupt mask and per-CPU base stay with the CPU. A context's entry returns the context to run next and its own context is finished for good. A context dropped before it ever ran ends its thread; one dropped while suspended mid-entry keeps its thread parked and its stack mapped.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        HS-010 makes hosted threads host threads. A host thread cannot be unwound from outside, so unmapping the stack of a parked thread would be unsafe; keeping it is the safe choice.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2016, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

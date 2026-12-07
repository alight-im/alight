import DocKit

/// DocKit conversion of `AH-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-018 — A hosted synchronous exception (section 18.4) is taken by calling…", path: "tarwin/decisions/ah/ah-018-a-hosted-synchronous-exception-section-18-4-is-b39795b1")
enum DecisionAH018AHostedSynchronousExceptionSection18B39795B1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A hosted synchronous exception (section 18.4) is taken by calling `HostedMachine.takeException` with a `HostedTrapFrame` and a cause, on the CPU and stack of the code that trapped: entry saves the interrupted mask in the frame, masks ordinary interrupts and runs the installed handler with the disposition (`systemCall`, `userFault`, `machineCheck`, `kernelPanic`); the return restores the mask from the frame and is a delivery point. Every kernel-origin fault is `kernelPanic`: hosted user copies fail instead of faulting (AH-010), so there is no expected kernel fault. Nesting is bounded per stack (`maximumExceptionDepth`); an exception beyond it is `kernelPanic` and the handler is not run. The first use of a lazy vector unit stays with `useExtendedUnit` (AH-013). No speculative-execution mitigation is applied on entry.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Host code cannot be trapped asynchronously without signals (AH-002), so the trap is the call that stands for the trapping instruction. The depth belongs to the stack because a handler may block and resume on another CPU. Section 25.8's mitigations guard a privilege boundary that a single host process does not have.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2026, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

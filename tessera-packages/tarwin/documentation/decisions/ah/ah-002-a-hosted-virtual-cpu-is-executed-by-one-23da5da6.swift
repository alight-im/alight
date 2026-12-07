import DocKit

/// DocKit conversion of `AH-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-002 — A hosted virtual CPU is executed by one host thread at a time and takes interrupts only…", path: "tarwin/decisions/ah/ah-002-a-hosted-virtual-cpu-is-executed-by-one-23da5da6")
enum DecisionAH002AHostedVirtualCpuIsExecuted23DA5DA6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A hosted virtual CPU is executed by one host thread at a time and takes interrupts only at delivery points on that thread: restoring the mask to unmasked, `pollInterrupts`, and `waitForInterrupt`. Nothing interrupts host code asynchronously (no signals).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec is silent on hosted delivery. Delivery at the places kernel code opens interrupts is the safe choice: host code that is not async-signal-safe is never interrupted, and masked sections keep exactly their hardware meaning.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2010, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

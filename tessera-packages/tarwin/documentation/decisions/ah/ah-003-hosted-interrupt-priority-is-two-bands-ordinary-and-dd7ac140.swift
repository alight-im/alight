import DocKit

/// DocKit conversion of `AH-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-003 — Hosted interrupt priority is two bands, ordinary and non-maskable.", path: "tarwin/decisions/ah/ah-003-hosted-interrupt-priority-is-two-bands-ordinary-and-dd7ac140")
enum DecisionAH003HostedInterruptPriorityIsTwoBandsDD7AC140 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted interrupt priority is two bands, ordinary and non-maskable. A non-maskable line and the stop request are delivered while ordinary interrupts are masked and do not nest in each other; within a band the lowest vector goes first (IPIs, then the deadline comparator, then device lines).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Mirrors the pseudo-NMI band section 18.1 requires for watchdog and profiling without inventing priorities the kernel does not define.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2011, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

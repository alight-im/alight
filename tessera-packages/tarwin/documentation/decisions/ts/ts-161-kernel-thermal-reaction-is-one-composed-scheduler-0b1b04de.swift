import DocKit

/// DocKit conversion of `TS-161` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-161 — Kernel thermal reaction is one composed scheduler operation: it reads the platform's…", path: "tarwin/decisions/ts/ts-161-kernel-thermal-reaction-is-one-composed-scheduler-0b1b04de")
enum DecisionTS161KernelThermalReactionIsOneComposed0B1B04DE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel thermal reaction is one composed scheduler operation: it reads the platform's current thermal ceiling and runs the cluster frequency pass before installing runtime class caps, all inside the scheduler lock. A frequency-hardware refusal arms the ordinary cluster pass for retry but never suppresses the work restrictions; when the platform publishes no operating points, class caps alone enforce the reaction.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 26.4 orders frequency limitation before work restriction but does not name the kernel composition boundary. One operation makes the ordering atomic with respect to scheduling, while the existing compact cluster chains keep the cost proportional to the affected cluster rather than the machine or resident-thread population.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 264, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

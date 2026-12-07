import DocKit

/// DocKit conversion of `PW-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-056 — In suspend-to-idle and connected standby a CPU is parked in the last state of its table…", path: "tarwin/decisions/pw/pw-056-in-suspend-to-idle-and-connected-standby-a-87a77823")
enum DecisionPW056InSuspendToIdleAndConnected87A77823 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        In suspend-to-idle and connected standby a CPU is parked in the last state of its table that the machine can bring it back from (`suspendState`): a state that stops the local timer needs a timer outside the CPU, a state that loses context needs the architecture port's save and restore (`IdleCapabilities`). Latency and residency are not considered.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        "Deepest idle state" (§26.1) cannot mean a state the CPU does not return from. A suspended system has no QoS mix whose latency could rule a state out, and the wake time is not known in advance for an interrupt wake, so residency cannot either.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1840, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

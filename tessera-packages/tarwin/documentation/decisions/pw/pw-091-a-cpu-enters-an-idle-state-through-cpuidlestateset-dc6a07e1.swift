import DocKit

/// DocKit conversion of `PW-091` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-091 — A CPU enters an idle state through CPUIdleStateSet.enterIdle(cpu:index:port:book:withdra…", path: "tarwin/decisions/pw/pw-091-a-cpu-enters-an-idle-state-through-cpuidlestateset-dc6a07e1")
enum DecisionPW091ACpuEntersAnIdleStateDC6A07E1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A CPU enters an idle state through `CPUIdleStateSet.enterIdle(cpu:index:port:book:withdrawals:bootNow:)` over an `IdleEntryPort`, which answers one of four things (`IdleStay`): the CPU stayed (with or without losing context), a wake had already been sent, the port did not enter this once (`refused`), or firmware or the processor does not take the state (`rejected`). After `refused` or `rejected` the CPU waits in the architectural state in the same pass, and the pass is counted against the state the path tried.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.7's governor and section 26.1's suspend both end in "the CPU idles"; if a state that cannot be entered returned to the idle loop instead, the loop would choose it again and spin at full power. A wake already sent is the one answer that must not wait.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1875, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

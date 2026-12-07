import DocKit

/// DocKit conversion of `HV-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-016 — The production composition between an Arm virtual timer and its vGIC is an admitted…", path: "tarwin/decisions/hv/hv-016-the-production-composition-between-an-arm-virtual-timer-e245b017")
enum DecisionHV016TheProductionCompositionBetweenAnArmE245B017 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The production composition between an Arm virtual timer and its vGIC is an admitted per-vCPU binding, not an implicit global device. Admission programs interrupt ID 27 as a level-triggered PPI only before that line is live; every CNTV_CTL/CNTV_CVAL/CNTV_TVAL/CNTVOFF write and every timer advance uses the timer value's atomic signal transition to drive exactly that vCPU's PPI. The binding is a value with no allocation or hidden controller state, and invalid CPUs or live lines fail closed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.4 makes architectural timers and the interrupt controller kernel devices but does not state where the timer output becomes vGIC input. Connecting them only through an explicit binding preserves separate architectural state ownership while making the level-triggered PPI contract and failure ordering provable. Refusing live-line reconfiguration avoids manufacturing or dropping an edge; a fixed bit write keeps delivery cost independent of timer, CPU or interrupt history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1566, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

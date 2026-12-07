import DocKit

/// DocKit conversion of `PW-092` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-092 — A state firmware or the processor rejects is withdrawn for that CPU…", path: "tarwin/decisions/pw/pw-092-a-state-firmware-or-the-processor-rejects-is-bcd51615")
enum DecisionPW092AStateFirmwareOrTheProcessorBCD51615 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A state firmware or the processor rejects is withdrawn for that CPU (`IdleStateWithdrawals`, one atomic 64-bit mask per CPU, so at most 64 states per CPU) until `reinstate(cpu:)`; `withdrawUnenterable` does the same at boot for every state the port does not admit. A request for a withdrawn state enters the deepest state at or below it that is left, and `schedulerStates(cpu:capabilities:withdrawals:into:)` hands the governor the table with withdrawn states unselectable at their own indices. A refusal withdraws nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Firmware tables describe states firmware then turns down (a `power_state` in the other PSCI layout, an MWAIT hint CPUID does not report); asking again on every idle pass costs a firmware call each time for the same answer. Indices stay stable because residency and the scheduler's statistics are per index. A refusal is about the moment (interrupts on, a pending wake), not the state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1876, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

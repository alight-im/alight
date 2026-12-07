import DocKit

/// DocKit conversion of `HV-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-023 — After a wait-for-interrupt exit the vCPU is idle until it is next entered.", path: "tarwin/decisions/hv/hv-023-after-a-wait-for-interrupt-exit-the-vcpu-be83ca04")
enum DecisionHV023AfterAWaitForInterruptExitBE83CA04 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        After a wait-for-interrupt exit the vCPU is idle until it is next entered. `VirtualCpu.run` on an idle vCPU enters only when the in-kernel controller has an interrupt deliverable to it; otherwise the creator thread blocks inside the call until the controller makes one deliverable (`VirtualCpuState.interruptArrived`) or `requestExit` is called, which returns a canceled exit and leaves the vCPU idle. The decision and the blocked flag are taken under the vCPU lock; the platform's sleep must latch a wake posted between the decision and the sleep (`runIdleAwareCpu`). `requestExit` kicks a vCPU in the guest, wakes a blocked one and is otherwise latched (`requestExitEffect`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §23.3 reports the wait exit and §23.4 puts the controller and the timers in the kernel, so the VMM cannot know when a timer interrupt ends the wait: only the kernel can hold the thread without polling. Reporting the exit first keeps the spec's exit kind and lets the VMM stop, snapshot or account an idle guest; blocking on re-entry means a VMM that simply loops costs nothing while the guest is idle. A cancellation must not consume the idle state, or a canceled VMM that re-enters would run the guest's wait loop without an interrupt.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1573, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

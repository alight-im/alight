import DocKit

/// DocKit conversion of `AH-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-028 — CPU idle states on the hosted machine (IdleStates.swift) are what the hardware does…", path: "tarwin/decisions/ah/ah-028-cpu-idle-states-on-the-hosted-machine-idlestates-ebb64cb5")
enum DecisionAH028CpuIdleStatesOnTheHostedEBB64CB5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        CPU idle states on the hosted machine (`IdleStates.swift`) are what the hardware does with a state, not the choice of one. `installIdleStates` gives CPUs a table of `HostedIdleState` values with the fields of tarwin-power's `CPUIdleState` (entry latency, wake latency including entry, minimum residency, whether the local timer stops, whether context is lost); index 0 must stop no timer and lose nothing, and a CPU with no table has only that architectural wait. `enterIdleState` is entered by the thread executing for the CPU and ends at a pending interrupt (masked or not), the machine's wake alarm aimed at the CPU, a reset, or the CPU's own comparator unless the state stops the local timer. With a wake already pending the CPU never leaves the running state and nothing is counted. Otherwise the CPU resumes one exit latency (wake latency minus entry latency) after the later of the wake event and the end of its entry, so a wake is served within the stated wake latency and never before the state is left; a reset does not wait. A wake's time is the counter where the wake was posted, not where the idle host thread noticed it. A comparator stopped by the state does not fire during the stay and fires when the CPU runs again. A context-losing state keeps the registers a port saves and restores around the firmware call (per-CPU base, interrupt mask, comparator, address space, performance counters, mitigation controls) and loses what the CPU cached: the translation cache is emptied and the branch predictor cleared. It is refused while interrupts are unmasked, while floating-point or vector state is live on the CPU, or while a protected-data alias is open. The machine counts entries, residency and context losses per CPU and state as hardware residency counters do. `enterSelectedIdleState` enters the state the scheduler recorded through `enterIdle(state:)`, or the shallowest when the choice names no state. `HostedIdleCapabilities` has the shape of tarwin-power's `IdleCapabilities` and reports both capabilities, since the wake alarm reaches a CPU whose timer stopped and registers are kept.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.7 item 2 has the governor weigh each state's wake latency and minimum residency, and section 26.1 parks CPUs in their deepest state; the cost and loss of a state is a hardware fact the kernel packages above could not otherwise meet in a host test. Stamping a wake where it is posted makes a manually driven counter give exact resume times whatever the host scheduler does. Refusing a power-down state with live floating-point state or an open alias turns the two things a real port would silently lose into a visible error; requiring a masked CPU matches PSCI `CPU_SUSPEND`, SBI `hart_suspend` and MWAIT entry, where a wake must not be handled before context is restored. Governor policy and the residency book stay in tarwin-sched and tarwin-power; the machine's own counts are the reference those can be compared with.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2036, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

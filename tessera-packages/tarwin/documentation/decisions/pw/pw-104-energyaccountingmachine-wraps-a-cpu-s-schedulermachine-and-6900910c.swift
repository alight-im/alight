import DocKit

/// DocKit conversion of `PW-104` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-104 — EnergyAccountingMachine wraps a CPU's SchedulerMachine and makes the scheduler's…", path: "tarwin/decisions/pw/pw-104-energyaccountingmachine-wraps-a-cpu-s-schedulermachine-and-6900910c")
enum DecisionPW104EnergyaccountingmachineWrapsACpuSSchedulermachine6900910C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `EnergyAccountingMachine` wraps a CPU's `SchedulerMachine` and makes the scheduler's accounting hooks the energy boundaries: `endCPUAccounting` closes the run, `beginCPUAccounting` opens one for the process of the *charging* thread at the frequency the CPU has, and the time between the two is charged to no process. A thread without an account (a kernel thread) is charged to nobody. A boundary the book refuses latches `energyAccountingFailed` and accounts nothing for that run.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The hooks are where the scheduler already separates one thread's time from the next, and `charging` is the owner of the scheduling context, so donated service is billed to the caller (section 12.5) without a second rule here. The switch itself is kernel work for neither process. A refused boundary means the composition passed a wrong clock or a dead account: reporting it is better than charging someone.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1888, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

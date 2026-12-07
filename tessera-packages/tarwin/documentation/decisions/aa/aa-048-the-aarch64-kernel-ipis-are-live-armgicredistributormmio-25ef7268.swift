import DocKit

/// DocKit conversion of `AA-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-048 — The aarch64 kernel IPIs are live: ArmGICRedistributorMMIO.installKernelIPIs(policy:regis…", path: "tarwin/decisions/aa/aa-048-the-aarch64-kernel-ipis-are-live-armgicredistributormmio-25ef7268")
enum DecisionAA048TheAarch64KernelIpisAreLive25EF7268 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The aarch64 kernel IPIs are live: `ArmGICRedistributorMMIO.installKernelIPIs(policy:registerWritePolls:)` applies `ArmKernelIPIRedistributorPlan` (AA-040) to the calling CPU's redistributor, waits for GICR_CTLR.RWP after the disable with a caller-bounded poll count, and returns true only when group, enable and the three priorities read back as written; `armSendKernelIPI(_:to:rangeSelectorsSupported:)` and `armBroadcastStopIPI()` write ICC_SGI1R_EL1. A CPU is sent no IPI before its own install returned true, because the install clears pending SGIs. `tests/IPIProbe/run.sh` runs two QEMU CPUs: a reschedule IPI reaches only the CPU named; a kcore remote call (KC-024) runs on the other CPU and answers with an IPI; three calls posted during a critical section of the target take one interrupt and run in order; a reschedule IPI stays pending in the target's redistributor while it holds a kcore interrupt-masking spin lock and arrives at unlock; a broadcast stop is delivered inside such a critical section ahead of an already pending reschedule, the stopped CPU reports OFF through PSCI and the sender does not receive its own broadcast. On QEMU older than 7.0, whose firmware is PSCI 0.2 and is refused by `ArmPSCIClient` (AR-038), the probe harness makes CPU_ON, AFFINITY_INFO and CPU_OFF through the package's SMC conduit directly.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 requires IPIs for rescheduling, remote calls and stopping CPUs; until now the package had only the encodings and the redistributor plan, with nothing that programmed a redistributor or proved delivery between CPUs. Reading the registers back is the only evidence a CPU has that its SGIs are in Group 1 and enabled (an SGI left in Group 0 arrives as FIQ and is never acknowledged, AA-047). Stop must work when the target has ordinary interrupts masked, which is what the pseudo-NMI priority is for; the probe holds the mask in thread context because exception entry masks PSTATE.I, behind which no priority is delivered.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2373, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

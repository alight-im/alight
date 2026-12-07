import DocKit

/// DocKit conversion of `AA-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-040 — aarch64 kernel IPIs are GIC SGIs 0 (reschedule), 1 (remote function call) and 2 (stop)…", path: "tarwin/decisions/aa/aa-040-aarch64-kernel-ipis-are-gic-sgis-0-reschedule-2851679c")
enum DecisionAA040Aarch64KernelIpisAreGicSgis2851679C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        aarch64 kernel IPIs are GIC SGIs 0 (reschedule), 1 (remote function call) and 2 (stop), all non-secure Group 1 (`ArmKernelIPI`). Reschedule and remote call use the ordinary priority 0xa0; stop uses the watchdog pseudo-NMI priority 0x10 so it is delivered while ICC_PMR masks ordinary interrupts. Only stop may be sent with IRM = 1 (all but self); the other two always name their targets. SGIs 3...15 stay disabled, and an acknowledged SGI outside 0...2 is not an IPI. `ArmKernelIPIRedistributorPlan` gives the per-CPU SGI-frame writes in order: disable all sixteen SGIs, set the group, write the three priority bytes, clear pending, enable the three.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 names the three uses but assigns no interrupt numbers or priorities. A CPU that holds an interrupt-masking lock must still stop for panic and power-off, which needs the pseudo-NMI band (AA-015); sharing the watchdog's priority keeps stop ahead of profiling in the four-bit priority space, which has no free value between them. Broadcasting only stop keeps reschedule and remote calls from waking idle CPUs, and lets panic stop the machine without reading CPU topology. Leaving unused SGIs disabled turns a stray one into a detectable fault.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1507, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

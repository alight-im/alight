import DocKit

/// DocKit conversion of `AH-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-042 — A hosted CPU's lazy vector units are part of what the CPU is: installProcessorUnits…", path: "tarwin/decisions/ah/ah-042-a-hosted-cpu-s-lazy-vector-units-are-ffb7dc7b")
enum DecisionAH042AHostedCpuSLazyVectorFFB7DC7B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A hosted CPU's lazy vector units are part of what the CPU is: `installProcessorUnits` gives offline CPUs a `HostedProcessorUnits` (which of SVE, SME and AMX, and the SVE and SME vector lengths), and a CPU can only be asked about itself (`processorUnits`). The port does not intersect for the kernel: `HostedProcessorUnits.common(with:)` is the intersection, and `offerExtendedUnits` is the per-CPU control the kernel sets to it; a CPU comes online offering what it has. A use of a unit the CPU does not offer is an undefined instruction (`useExtendedUnit` returns nil and runs nothing, counted); a first use fixes the thread's vector length at the offered one; a restore of a thread that used a unit, or a vector length, the CPU does not offer is refused as `HostedFrameFault.unitUnavailable` and changes nothing. A thread with shorter vectors than the CPU offers is loaded at its own length.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 supports heterogeneous cores and counts a feature as present only if every core has it, without saying what a core does with state it cannot hold. Hardware would lose the unit's state or cut the vectors down silently; refusing and counting (AH-011) keeps a kernel that offered per-core features observable in a host test. Reading only the calling CPU matches identification registers, so the hosted bring-up has the same per-CPU step as hardware.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2050, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

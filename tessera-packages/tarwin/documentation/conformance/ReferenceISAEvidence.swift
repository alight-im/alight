import DocKit

/// Conceptual documentation for reference-ISA evidence: what the physical
/// machine inventory proves, why it is all-core evidence and how that machine
/// width binds the rest of the archive.
@DocPage(title: "Tarwin reference-ISA evidence", path: "tarwin/conformance/reference-isa")
enum ReferenceISAEvidence {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A physical reference machine is not accepted on the strength of a marketing architecture name. Section 5.1 makes a specific architectural population mandatory, and conformance evidence must show that every mandatory facility is present on every logical processor of the machine. The reference-ISA artifact is therefore a positive machine inventory, not a kernel boot message or a list of features the adapter happened to notice. It binds the collection identifier, architecture, immutable reference serial and exact TVISA target, then enumerates the required facility rows and the machine's logical CPU population. A facility present on only some cores is absent for Tarwin's purposes unless a normative heterogeneous-placement rule explicitly says otherwise.
        """#)

        DocText("Architecture-specific populations").docHeading(1).tocID("architecture-populations")

        DocText(#"""
        The aarch64 population binds the base TVISA target, EL2 with FEAT_VHE, FEAT_PAN and PAN2, FEAT_TGran16, GICv3, the generic timer and PSCI 1.1. The rv64 population binds the base target, RVA23S64 including its hypervisor and supervisor-memory extensions, supervisor control-flow protection, AIA and SBI 2.0. x64 is deliberately split by virtualization backend: VMX evidence must include EPT, unrestricted guest and posted interrupts, while SVM evidence must include NPT and AVIC. Both share the x64.v3, user and supervisor CET, SMEP, SMAP, UMIP, x2APIC and invariant-TSC population. An x64 inventory row that does not name VMX or SVM is not evidence at all, because those are architecturally different positive populations rather than interchangeable labels.
        """#)

        DocText("Machine width as cross-archive identity").docHeading(1).tocID("machine-width")

        DocText(#"""
        The logical CPU count in this artifact is the canonical width of the physical machine for the whole collection. Section 32 limit captures must use exactly that width as both `machine-processors` and `concurrent-actors`; otherwise a partially started machine could weaken the every-processor concurrency proof. Performance captures must use the same width as `machine-processors`, while `measurement-cores` may be narrower because some experiments are intentionally per-core or use a bounded number of cores. Series consistency then fixes that measurement width across systems and trials. This separation prevents two different substitutions: a laboratory cannot invent a smaller machine population, and it also cannot vary the width of the experiment underneath a geometric-mean comparison.
        """#)

        DocText("Serialization and review boundary").docHeading(1).tocID("serialization-review")

        DocText(#"""
        ReferenceEvidenceKit serializes only the complete positive inventory for an admissible physical row. That is intentional: if hardware discovery has not established a mandatory facility on every logical processor, the machine is not a reference machine and the correct outcome is to repair the laboratory inventory or choose another machine, not to archive a weakened facility table. The serializer enforces the section 32 processor ceiling, the exact x64 backend population and the artifact byte bound, while the controller independently reparses and seals the artifact. Serialization is therefore transcription hygiene. The truth of the hardware observation, including firmware configuration and whether the observed processors really are the whole machine, remains laboratory evidence reviewed through the immutable boot log, board configuration and raw captures.
        """#)

        DocText(#"""
        The artifact does not stand alone. The reference-evidence record binds it beside the approved inventory, measured boot log, board configuration, platform capabilities, workload method artifacts and Linux comparator provenance. The approved inventory is byte-identical to the canonical collection manifest, so a per-machine hand edit cannot select a different fleet definition. Platform capabilities then supply the machine-checkable section 5.2 facts such as firmware and table generation, IOMMU coverage, root of trust, memory, storage and entropy. Together those artifacts turn a reference serial into a reviewable physical machine rather than a name shared by convenience across benchmark runs.
        """#)

        DocText("Preflight before an expensive campaign").docHeading(1).tocID("preflight")

        DocText(#"""
        Reference machines are scarce and a full collection campaign boots every one of them through hundreds of cases. Discovering after the fact that one artifact was malformed (a substituted serial, a partial feature population, a digest computed over the wrong bytes) would waste the campaign and, worse, tempt a laboratory into repairing the archive by hand. The `tarwin-reference-preflight` tool therefore validates one machine's already written artifacts against the exact rows of the collection manifest before the campaign runs. It reuses the controller's own parsers rather than a parallel implementation, so a passing preflight means the machine-checkable artifact population is internally valid exactly as acceptance will parse it. Exit zero is deliberately not acceptance: sealing, scoring and laboratory review still belong to the controller, and the truth of the hardware observations still belongs to the laboratory. What preflight removes is the avoidable class of failure in which transcription mistakes, rather than measurements, decide whether a train can be evaluated at all.
        """#)
    }
}

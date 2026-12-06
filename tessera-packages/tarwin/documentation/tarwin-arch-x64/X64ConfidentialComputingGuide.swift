import DocKit

/// Conceptual documentation for x64 confidential-computing discovery evidence.
@DocPage(title: "x64 confidential computing evidence", path: "tarwin/arch-x64/confidential-computing")
enum X64ConfidentialComputingGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Confidential virtual machines are not admitted from a vendor name, a model string or a single CPUID flag. The x64 architecture package now exposes exact AMD memory-encryption evidence and deliberately separates discovery, firmware enablement, machine-control publication and guest composition. This page describes the architectural evidence boundary; creating a confidential guest, protecting its memory and producing attestation evidence remain hypervisor and machine-composition responsibilities.
        """#)

        DocText("CPUID capability is not enablement").docHeading(1).tocID("capability-not-enablement")

        DocText(#"""
        CPUID.8000001F supplies two independent classes of facts. EAX enumerates instructions and facilities such as SME, SEV, SEV-ES, SEV-SNP, Secure TSC, RMPREAD, segmented RMP, debug-state swap and allowed SEV-feature reporting. EBX supplies encryption geometry: the page-table C-bit position in bits 5...0 and the reduction in system physical-address width in bits 11...6. Tarwin exposes all of these facts exactly rather than reducing them to one boolean. A feature bit without firmware enablement is not a usable confidential machine, and firmware status without the corresponding CPU capability is not either.
        """#)

        DocText(#"""
        The C-bit position is architectural state-encoding geometry, not a bit the kernel may choose. Machine-wide intersection therefore requires the same C-bit position on every CPU; a heterogeneous position has no common confidential-memory encoding and intersection returns nil so composition remains fail-closed. Physical-address reductions are different evidence: they constrain representable width rather than naming a different encryption encoding, so intersection keeps the larger reduction and therefore the narrower width both CPUs can represent.
        """#)

        DocText("Paired SEV status").docHeading(1).tocID("paired-status")

        DocText(#"""
        MSR_AMD64_SEV is read-only firmware/machine status. Its SEV, SEV-ES and SEV-SNP enablement bits are paired with CPUID capabilities in one per-CPU evidence value. SEV is usable only when both sides agree. SEV-ES additionally depends on usable SEV, and SEV-SNP depends on the complete SEV/SEV-ES chain. A malformed machine that enumerates or enables only a later bit cannot leapfrog the earlier architectural modes. `strongestAdmission` reports exactly the strongest surviving mode: unavailable, SEV, SEV-ES or SEV-SNP.
        """#)

        DocText(#"""
        RMPREAD and Secure TSC are not generic independent CPU features in Tarwin's model. They become usable only when their CPUID evidence accompanies the complete usable SEV-SNP chain. This prevents a composition from exposing SNP management instructions or time evidence on a machine whose confidential-guest mode was never admitted.
        """#)

        DocText("SYSCFG and activation remain distinct").docHeading(1).tocID("activation")

        DocText(#"""
        MSR_AMD64_SYSCFG carries separate memory-encryption, SNP and VMPL control bits. The architecture exposes them as control-publication evidence rather than treating them as discovery. In particular, firmware status can admit SEV-SNP even before Tarwin's own control publication is complete; conversely, a set SYSCFG bit is never enough to invent CPU capability or firmware support. Memory-encryption key setup, RMP population, ASID policy, measurement, launch and attestation are outside this evidence layer.
        """#)

        DocText("Intel TDX boundary").docHeading(1).tocID("tdx")

        DocText(#"""
        The architecture does not infer Intel TDX host support from a scalar CPUID bit. A usable TDX host is evidence of the initialized TDX module and its SEAM behavior, including successful module initialization and exact error handling. Until that module-facing evidence exists, TDX remains unadmitted rather than optimistically detected. This is intentional fail-closed behavior: confidential-guest admission must never confuse an instruction-family or marketing feature with a machine that can actually protect a guest.
        """#)

        DocText("Tests and composition use").docHeading(1).tocID("tests")

        DocText(#"""
        Host tests exercise feature and status decomposition, every representable six-bit C-bit position and reduction, encrypted physical-width edges, the exact SEV/SEV-ES/SEV-SNP dependency chain, SNP-dependent instruction evidence, control publication and machine-wide intersection including heterogeneous geometry. Composition still owns reading the CPUID leaf and MSRs on each CPU, serializing any activation writes and deciding whether a heterogeneous CPU may remain online with confidential work confined away from it.
        """#)
    }
}

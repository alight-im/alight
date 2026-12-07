import DocKit

/// DocKit conversion of `BO-124` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-124 — aarch64 processor publication over the PSCI CPU_ON transport is bound to mechanism…", path: "tarwin/decisions/bo/bo-124-aarch64-processor-publication-over-the-psci-cpu-on-2530156d")
enum DecisionBO124Aarch64ProcessorPublicationOverThePsci2530156D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        aarch64 processor publication over the PSCI CPU_ON transport is bound to mechanism evidence admitted through the immutable handoff before any publication write or machine-visible doorbell. `AArch64PSCIStartTransaction` validates the inventory request's canonical MPIDR encoding — affinity levels zero through two in the low 24 bits, affinity level three in bits 32 through 39 and nothing else — and the nonzero instruction-aligned entry point before any monitor call, publishes the already written transition fields across a release fence, then issues exactly one SMC64 CPU_ON through the architecture-supplied primitive. Every DEN0022 return code is exact named evidence, the unrecognized remainder carries the raw return word, and `alreadyOn` or `onPending` is machine-visible proof a start already exists rather than a reason to ring again; validation failure changes no machine state and a refusal after the call is never retried, because it does not prove the doorbell never reached firmware. Device-tree admission distinguishes malformed structure, absent or duplicated `/psci` nodes, malformed properties, an unsupported compatible interface, a missing method, a well-formed non-SMC conduit and explicit not-okay status; ACPI admission revalidates the complete RSDP/XSDT chain at the point of use and requires exactly one checksum-valid fixed table whose ARM boot flags carry zero reserved bits, the PSCI-compliant bit set and the HVC bit clear. `EarlyBootComposition.admitAArch64PSCI` selects the device-tree root as authoritative when present and fixed ACPI only otherwise; re-admission is exact evidence, and publication or startup over `.psciCPUOn` without admission fails before any machine-visible transition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DEN0022 0.2+, ACPI 6.6 §5.2.9 and Tarwin §6 require exact processor-startup evidence, but CPU_ON has no acknowledgement and a repeated doorbell can start the same processor twice. Total pre-call validation and one-shot terminal interpretation are therefore part of correctness rather than conservative policy. The two firmware shapes must collapse to the same SMC-conduit proof because the EL2 kernel cannot use HVC to reach a secure monitor. Tests: `AArch64PSCIDiscoveryTests`, `AArch64PSCIStartTransactionTests` and `EarlyBootCompositionTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 169, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

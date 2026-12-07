import DocKit

/// DocKit conversion of `BO-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-032 — Kernel-handoff publication requires an architecture-tagged secondary-processor hold…", path: "tarwin/decisions/bo/bo-032-kernel-handoff-publication-requires-an-architecture-tagged-04092a2c")
enum DecisionBO032KernelHandoffPublicationRequiresAnArchitecture04092A2C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel-handoff publication requires an architecture-tagged secondary-processor hold proof matching the measured kernel's ELF machine. The proof is constructed only from fresh complete-inventory evidence: PSCI 1.1 or later AFFINITY_INFO on aarch64, authoritative not-started evidence on x64, or SBI HSM status on rv64. Both the UEFI post-exit writer and the raw-SoC preparation reject a missing or wrong-architecture proof before publishing or installing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.6 makes other CPUs held part of the kernel entry state, but Boolean validators alone allowed the composition to publish a complete-looking TBIB without proving that invariant or to use evidence gathered for another architecture. The proof token cannot itself stop time, so its contract still requires architecture code to query at the final pre-entry point and never restart a CPU; what it removes is accidental omission and cross-architecture substitution inside the boot composition.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 305, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

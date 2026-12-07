import DocKit

/// DocKit conversion of `BO-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-037 — A UEFI measured-kernel handoff is published only when TBIB carries both a nonzero RSDP…", path: "tarwin/decisions/bo/bo-037-a-uefi-measured-kernel-handoff-is-published-only-d272b59a")
enum DecisionBO037AUefiMeasuredKernelHandoffIsD272B59A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A UEFI measured-kernel handoff is published only when TBIB carries both a nonzero RSDP physical address and a nonzero UEFI system-table physical address. The raw-SoC composition does not use that UEFI-only handoff path and may validly leave both fields zero. Table authentication and memory-map retention remain separate proofs; these nonzero fields are the composition invariant, not evidence by themselves.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §5.2 makes ACPI mandatory on UEFI systems and §6.6/Appendix A.1 carry the firmware tables through boot. Allowing the UEFI composition to omit either field would produce a kernel without the platform firmware evidence it is specified to receive, while imposing the same invariant on raw payloads would contradict the device-tree-only boot chain.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 288, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

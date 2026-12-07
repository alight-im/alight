import DocKit

/// DocKit conversion of `HV-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-020 — Direct interrupt injection on aarch64 uses GICv4.1 only: GITS_TYPER.VLPIS and VMAPP…", path: "tarwin/decisions/hv/hv-020-direct-interrupt-injection-on-aarch64-uses-gicv4-1-6da3bbfa")
enum DecisionHV020DirectInterruptInjectionOnAarch64Uses6DA3BBFA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Direct interrupt injection on aarch64 uses GICv4.1 only: GITS_TYPER.VLPIS and VMAPP with every redistributor reporting VLPIS and RVPEID. GICv4.0-only hardware takes the software vITS path. A route is injected directly only when its source is a physical device assigned to the machine, its target vCPU has a mapped vPE and its INTID fits the vPE tables; every other route is delivered by the kernel through the vITS. vLPIs use the vPE's default doorbell (no per-interrupt doorbell), requested only when the vCPU blocks. A vPE is resident exactly while its vCPU is in the guest and follows its thread with VMOVP before the next entry.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.4 says "GICv4.1 direct injection where present" and nothing about GICv4.0, whose per-vLPI doorbells and vPE proxy devices are a separate mechanism; one supported hardware form keeps the path exact
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1570, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

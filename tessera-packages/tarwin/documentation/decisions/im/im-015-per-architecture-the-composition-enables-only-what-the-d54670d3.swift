import DocKit

/// DocKit conversion of `IM-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-015 — Per architecture the composition enables only what the handoff cannot: on x64 EFER.NXE…", path: "tarwin/decisions/im/im-015-per-architecture-the-composition-enables-only-what-the-d54670d3")
enum DecisionIM015PerArchitectureTheCompositionEnablesOnlyD54670D3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Per architecture the composition enables only what the handoff cannot: on x64 EFER.NXE, CR4 OSFXSR, OSXMMEXCPT, OSXSAVE, SMEP, SMAP and UMIP and XCR0 = x87, SSE, AVX, then its own CR3, GDT, TSS, IDT and GS base, with the per-CPU speculation word taken from the architecture package's admission of the processor (a refused processor does not come up); on aarch64 the VHE host regime (HCR_EL2 E2H, TGE, RW), CPTR_EL2 FPEN, the architecture package's TCR and MAIR for 48-bit 16 KiB halves, and SCTLR_EL2 M, C, SA, I and WXN over the entry shim's control-flow bits, with 16 KiB pages and 32 MiB blocks encoded by the composition; on rv64 Sv48 through the architecture package. Forward-edge enforcement is IM-016.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §6.7 has each CPU enable its security features before other kernel code; the architecture packages provide the register primitives and the entry shims, not the order.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2258, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

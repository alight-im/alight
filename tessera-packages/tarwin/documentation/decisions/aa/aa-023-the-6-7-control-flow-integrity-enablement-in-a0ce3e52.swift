import DocKit

/// DocKit conversion of `AA-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-023 — The §6.7 control-flow-integrity enablement in the aarch64 entry shim sets SCTLR_EL2…", path: "tarwin/decisions/aa/aa-023-the-6-7-control-flow-integrity-enablement-in-a0ce3e52")
enum DecisionAA023The67ControlFlowIntegrityA0CE3E52 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The §6.7 control-flow-integrity enablement in the aarch64 entry shim sets SCTLR_EL2 EnIA, EnIB, EnDA, EnDB and BT after installing keys, and leaves BT0 clear. FEAT_BTI and a nonzero pointer-authentication encoding are probed fail-closed in the shim because aarch64.base makes both mandatory; exact encoding validation remains composition admission. Every exported entry primitive carries a `bti c` landing pad, and the kernel image is compiled with branch protection so guarded kernel text never depends on how a call site is constructed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 lists BTI and PAC keys among per-CPU security features but does not assign control-register state or pad policy. Enabling every key class is uniform and cheaper than tracking which classes composition uses; BT0 is excluded because EL0 forward-edge policy belongs to process composition, not the host entry. Pads at every exported function are hint-space instructions when enforcement is off, so the uniform rule has no cost and removes a cross-language coupling.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1483, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

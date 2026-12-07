import DocKit

/// DocKit conversion of `AA-081` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-081 — PSCI suspend bookkeeping uses the transition root's descriptor format for both halves…", path: "tarwin/decisions/aa/aa-081-psci-suspend-bookkeeping-uses-the-transition-root-s-36bcec91")
enum DecisionAA081PsciSuspendBookkeepingUsesTheTransition36BCEC91 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        PSCI suspend bookkeeping uses the transition root's descriptor format for both halves of its address proof: the suspend block's virtual storage must lie above `armKernelHalfBase` for that format, and its own physical frame, firmware resume entry and pointer-authentication key frame may use that format's physical output width. The transition root itself remains translation-table backing below 2^48 under AA-059 in either regime.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md sections 12.7 and 26.1 require idle power-down entry to restore through physical firmware entry points, and section 13.1 gives aarch64 a wider kernel range and output-address width with FEAT_LPA2, but does not impose a 48-bit ceiling on ordinary pinned control memory. CPU_SUSPEND is entered only after the boot transition root has established the machine's regime, so that root carries the exact format evidence the validator needs. Widening the pinned frames while keeping the table root narrow makes memory at or above 2^48 usable in the 52-bit regime without changing the 48-bit refusal; host tests cover block, entry, key and root addresses at both boundaries.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2912, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

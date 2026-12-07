import DocKit

/// DocKit conversion of `AR-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-035 — AArch64 SME lazy state is split into exact architectural ownership pieces: SVCR carries…", path: "tarwin/decisions/ar/ar-035-aarch64-sme-lazy-state-is-split-into-exact-0d428ab1")
enum DecisionAR035Aarch64SmeLazyStateIsSplit0D428AB1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        AArch64 SME lazy state is split into exact architectural ownership pieces: SVCR carries only SM and ZA bits, streaming-mode z0...z31/p0...p15 use a dynamic image with no FFR, and ZA plus SME2 ZT0 use a dynamic `128+svl*svl` byte image. Tarwin exposes SME2 with SMCR.EZT0 enabled and SMCR.FA64 disabled; consequently FFR is not architectural streaming-mode state. The assembly refuses streaming copies unless SVCR.SM is live and FA64 is clear, refuses ZA/ZT copies unless SVCR.ZA is live and EZT0 is enabled, validates the current RDSVL length, extent, alignment and zero reserved headers. The exposed image is complete.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.10 requires lazy extended-vector state to save and restore complete architectural state without imposing a maximum-width allocation, while SME/SME2 expose dynamic lengths and optional ZT0. Splitting SVCR, streaming vectors and matrix state matches their independent enable bits; exact length, alignment and reserved-header validation prevents partial or foreign images from becoming thread state. Excluding FFR follows the exposed FA64-disabled SME2 profile rather than dropping architectural state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1550, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

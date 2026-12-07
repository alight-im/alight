import DocKit

/// DocKit conversion of `AR-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-006 — rv64 user shadow stacks use the Zicfiss write-only leaf encoding R=0/W=1/X=0 with User=1.", path: "tarwin/decisions/ar/ar-006-rv64-user-shadow-stacks-use-the-zicfiss-write-1a88fe37")
enum DecisionAR006Rv64UserShadowStacksUseThe1A88FE37 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 user shadow stacks use the Zicfiss write-only leaf encoding R=0/W=1/X=0 with User=1. A new user shadow stack starts empty at its page-aligned end, and the user SSP is part of every user trap frame at byte 552. Because `ssp` is one architectural CSR across the user/supervisor transition, user trap entry captures and zeroes it, restores the current kernel thread's supervisor SSP from the per-CPU transition slot, and user return does the reverse before SRET.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.3 requires Zicfiss user shadow stacks and section 8.3 requires supervisor shadow stacks, but Tarwin does not define how one `ssp` CSR is switched across privilege boundaries. Linux's Zicfiss entry code likewise captures user SSP on entry and restores it on return; extending that handoff with an explicit supervisor-SSP slot is the narrowest design that lets both user and supervisor shadow stacks remain active without trusting a stale or user-controlled SSP.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1322, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

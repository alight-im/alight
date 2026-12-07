import DocKit

/// DocKit conversion of `GP-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-040 — Recovery indication is reset when the driver reports exact reconstruction or the…", path: "tarwin/decisions/gp/gp-040-recovery-indication-is-reset-when-the-driver-reports-9a7b5200")
enum DecisionGP040RecoveryIndicationIsResetWhenThe9A7B5200 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Recovery indication is `reset` when the driver reports exact reconstruction or the recovery stayed at context scope, and `deviceLost` otherwise; an escalated recovery indicates every context again, and engine or device recovery always ends in a strictly newer epoch that withdraws all contexts of the old one. A context recovery keeps the device epoch.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md sections 15 and 27 require explicit indication before a new epoch accepts work and transparency only when exact, but leave the per-scope epoch rule and the effect of escalation on already-indicated clients open.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2352, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

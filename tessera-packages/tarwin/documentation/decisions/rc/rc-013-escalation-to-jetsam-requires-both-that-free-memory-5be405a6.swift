import DocKit

/// DocKit conversion of `RC-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-013 — Escalation to jetsam requires both that free memory sits at or below critical after the…", path: "tarwin/decisions/rc/rc-013-escalation-to-jetsam-requires-both-that-free-memory-5be405a6")
enum DecisionRC013EscalationToJetsamRequiresBothThat5BE405A6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Escalation to jetsam requires both that free memory sits at or below critical after the pass and that every rung is empty (`escalationAfterPass`): a pass that produced little because pages were pinned or compression was in flight is retried, since the means exist and killing a process whose memory the rungs could still free would terminate what the kernel could have reclaimed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.10 rule 3's condition is "when reclamation cannot keep free memory above the critical threshold": cannot, not did-not-yet. Reading it as one slow pass would jetsam processes while purgeable memory remained.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2951, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

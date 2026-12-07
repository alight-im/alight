import DocKit

/// DocKit conversion of `EX-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-028 — Thread.setRealtime refusal splits two spec distinct errors: policy refusal (qos over…", path: "tarwin/decisions/ex/ex-028-thread-setrealtime-refusal-splits-two-spec-distinct-errors-49b2a57c")
enum DecisionEX028ThreadSetrealtimeRefusalSplitsTwoSpec49B2A57C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Thread.setRealtime` refusal splits two spec distinct errors: policy refusal (qos over the job cap, AccessDenied 4) and a missing tessera.thread.realtime entitlement (NotEntitled 5). The boundary outcome enum carries them separately.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec lists NotEntitled among the realtime errors and the §4 enum gives it its own code; an earlier lumped "denied" outcome collapsed both into AccessDenied.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 710, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

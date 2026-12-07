import DocKit

/// DocKit conversion of `PD-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-018 — A control request that stalls or fails halts the default endpoint only for itself: when…", path: "tarwin/decisions/pd/pd-018-a-control-request-that-stalls-or-fails-halts-07fb2a36")
enum DecisionPD018AControlRequestThatStallsOr07FB2A36 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A control request that stalls or fails halts the default endpoint only for itself: when other control requests are queued behind it the driver resets the endpoint at once and resumes at the next queued request, which runs normally. Other endpoints keep PD-010's rule.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        With control requests submitted through the ring, several class drivers (one per interface) share the default endpoint; cancelling one driver's requests because another's was refused would make a stall, which USB 2.0 §8.5.3.4 defines as the answer to one request, into a fault for bystanders.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2334, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

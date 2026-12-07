import DocKit

/// DocKit conversion of `PD-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-020 — The host side trusts nothing from the ring's client: every offset and length is checked…", path: "tarwin/decisions/pd/pd-020-the-host-side-trusts-nothing-from-the-ring-5a6cbea7")
enum DecisionPD020TheHostSideTrustsNothingFrom5A6CBEA7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The host side trusts nothing from the ring's client: every offset and length is checked against the region before the bus is touched, output data and packet lengths are read once, and a client that breaks ring discipline has its session ended and its queued transfers cancelled. A session has at most 64 requests on the bus; when the client leaves no room for a completion the host keeps it, stops reading that session's requests and publishes in order once there is room, so memory held for a session is bounded and no completion is dropped.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19 puts drivers in separate processes with no trust between them, and A.4 says a hostile peer may modify any shared word at any time. Without the limit and the backpressure a client that never reads could grow the host without bound.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2336, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

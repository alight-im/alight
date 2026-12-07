import DocKit

/// DocKit conversion of `NET-104` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-104 — Ping echo tracking is PingTracker in owner-supplied fixed words: outstanding requests…", path: "tarwin/decisions/net/net-104-ping-echo-tracking-is-pingtracker-in-owner-supplied-0c2e2787")
enum DecisionNET104PingEchoTrackingIsPingtrackerIn0C2E2787 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ping echo tracking is `PingTracker` in owner-supplied fixed words: outstanding requests chain in emission order with a keyed sequence index, deadlines expire as a prefix because the pump clock is monotonic and every deadline is emission plus the same timeout, a full tracker refuses a new request, the owner may move it into larger storage, and a re-emitted sequence after sixteen-bit wrap replaces its first tracking. Completed outcomes occupy a bounded ring; when the owner stops draining, the newest completion overwrites the oldest undrained one.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21 requires ping evidence but does not state an allocation-free queue shape or overflow rule. Emission-order expiry costs the expired requests rather than every outstanding request, and the keyed index avoids scanning unrelated requests. Refusing when full keeps the owner responsible for capacity; overwriting only an undrained oldest outcome preserves recent evidence without pretending backpressure can create storage. Tests: `PingTrackerTests`; benchmark: `PingTrackerBenchmarkTests.testChurnCostDoesNotGrowWithTheRequestsOutstanding`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3097, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

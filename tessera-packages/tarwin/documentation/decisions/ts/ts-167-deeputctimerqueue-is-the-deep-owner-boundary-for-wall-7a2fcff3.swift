import DocKit

/// DocKit conversion of `TS-167` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-167 — DeepUTCTimerQueue is the deep owner boundary for wall-clock timers: it fixes one pinned…", path: "tarwin/decisions/ts/ts-167-deeputctimerqueue-is-the-deep-owner-boundary-for-wall-7a2fcff3")
enum DecisionTS167DeeputctimerqueueIsTheDeepOwnerBoundary7A2FCFF3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DeepUTCTimerQueue` is the deep owner boundary for wall-clock timers: it fixes one pinned `OneShotTimers` queue to the UTC domain, arms and drains deadlines in UTC, and publishes only the earliest window's current Boot projection into a deadline-center registration validated as Boot-domain. UTC steps, slews and leap smears therefore never rewrite timer objects; the owner recomputes and republishes the projection under the same lane serialization. A clock sample failure is explicit unavailable evidence, while failure to arm before UTC exists is a caller-visible refusal rather than an estimated wall-clock deadline. UTC wake-source timers fold into system sleep through the same Boot projection and can program the independent wake alarm.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.1 defines UTC as a smeared/stepped wall clock and section 17.2 requires timers on a clock with wake-source behavior, but does not state how a UTC timer meets a Boot-time architectural comparator. Keeping the timer domain UTC is required for correct firing across clock correction; projecting only the coalesced root keeps comparator work independent of timer count and matches TS-165's cross-subsystem center contract. Tests: `DeepUTCQueueTests`; benchmark: `testUTCPublicationBenchmark`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3006, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

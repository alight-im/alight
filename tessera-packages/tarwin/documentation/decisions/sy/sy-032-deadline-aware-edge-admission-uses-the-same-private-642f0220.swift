import DocKit

/// DocKit conversion of `SY-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-032 — Deadline-aware edge admission uses the same private-insertion rule as the condition…", path: "tarwin/decisions/sy/sy-032-deadline-aware-edge-admission-uses-the-same-private-642f0220")
enum DecisionSY032DeadlineAwareEdgeAdmissionUsesThe642F0220 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Deadline-aware edge admission uses the same private-insertion rule as the condition sample: the monotonic clock is sampled before insertion and again before the scheduler block is committed, and expiration in that window retracts the insertion without a wake/ready pair. Inside the commit critical section the second condition sample runs before the second clock sample, so an observed completion wins when both edges occur inside one bounded arming section; a deadline already reached at entry times out before insertion. `ThreadParker.parkTimed` exposes the same rule for parking.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.1 requires blocking until a condition and LibTessera's timed waits allow timeout races but do not define the instant before a block is committed. Sampling the clock twice closes the interval in which a timer could otherwise complete a ticket the scheduler does not yet own. Completion-first inside the commit section avoids discarding evidence already observed; entry-expiration first preserves the meaning of a deadline that had passed before the wait began.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3046, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

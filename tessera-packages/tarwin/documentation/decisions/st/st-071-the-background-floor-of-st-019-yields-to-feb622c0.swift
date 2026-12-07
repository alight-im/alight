import DocKit

/// DocKit conversion of `ST-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-071 — The Background floor of ST-019 yields to the section 20.2 latency target.", path: "tarwin/decisions/st/st-071-the-background-floor-of-st-019-yields-to-feb622c0")
enum DecisionST071TheBackgroundFloorOfSt019FEB622C0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Background floor of ST-019 yields to the section 20.2 latency target. Each hardware queue records the newest accepted request id at the moment a Utility or Background request last left its device lanes (`laneLowMark`). While the oldest ready request of a class at or above UserInitiated was accepted no later than that mark, it has already had its one lower-class request in flight ahead of it, and Background below its floor gets neither the reserved lane (depth above one) nor the depth-one turn; it gets it once those requests are issued, which is bounded by the pending table. Before this a read that arrived behind an in-flight Utility request on a single-deep queue could wait for a second, Background, request.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 20.2 states the target per request ("waits at most one in-flight request per queue behind lower classes") and states no minimum Background share; the floor is this implementation's starvation guard (ST-019) and must not break the target. The on-target Storage case found the violation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2557, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `TS-172` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-172 — Deep timer interrupt service is split at the comparator boundary…", path: "tarwin/decisions/ts/ts-172-deep-timer-interrupt-service-is-split-at-the-57e9e7e7")
enum DecisionTS172DeepTimerInterruptServiceIsSplit57E9E7E7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Deep timer interrupt service is split at the comparator boundary: `beginComparatorInterrupt` consumes the one-shot interrupt, samples the center root with its live registration key and drains only lane-owned queues; external owners use that key to drain and republish their own bounded queues before `finishComparatorInterrupt` programs the single comparator. `DeepNextDeadline` therefore carries its source key, lane-owned source keys are explicit, and `DeepUTCTimerQueue` has a drain-and-publish form.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.2 requires one per-CPU architectural comparator for coalesced timers but does not say how independently owned timer queues learn that the comparator fired for them. Scanning every subsystem at interrupt time grows with the machine, while using the center root without identity cannot name the owner. The pre-drain live key is exact routing evidence under the same lane serialization; splitting before reprogramming lets the external owner's post-drain publication be included in the one comparator write. Tests: `DeepUTCQueueTests.testSplitComparatorInterruptRoutesAndDrainsUTCSourceBeforeReplan` and `DeepTimerLaneTests`; benchmark: `testUTCDrainAndPublishBenchmark`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3089, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

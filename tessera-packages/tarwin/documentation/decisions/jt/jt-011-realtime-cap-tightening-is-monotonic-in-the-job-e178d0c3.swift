import DocKit

/// DocKit conversion of `JT-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "JT-011 — Realtime-cap tightening is monotonic in the job's own stored cap once that cap exists.", path: "tarwin/decisions/jt/jt-011-realtime-cap-tightening-is-monotonic-in-the-job-e178d0c3")
enum DecisionJT011RealtimeCapTighteningIsMonotonicInE178D0C3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Realtime-cap tightening is monotonic in the job's own stored cap once that cap exists. A replacement explicit cap must be no larger than the stored cap even when a later ancestor tightening currently masks it; only before the first stored cap is the ancestry-effective ceiling the comparison. Resetting a stated cap to inheritance remains refused.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        JT-010 made the stated cap monotonic even while masked, but comparing every replacement with the ancestry-effective value froze the stored cap once an ancestor tightened below it: even a strictly tighter replacement above the mask was rejected. Using the stored cap when present preserves exact ownership of the job's own policy axis without letting a first cap widen the ancestry ceiling. Test: `JobTreeTests.testMaskedRealtimeCapStillTightensMonotonically`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 51, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

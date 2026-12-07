import DocKit

/// DocKit conversion of `TS-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-024 — Cluster utilization for frequency selection is an EWMA with weight 1/4 per accounting…", path: "tarwin/decisions/ts/ts-024-cluster-utilization-for-frequency-selection-is-an-ewma-51a33239")
enum DecisionTS024ClusterUtilizationForFrequencySelectionIs51A33239 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Cluster utilization for frequency selection is an EWMA with weight 1/4 per accounting window, biased upward in both directions; the first window is adopted directly rather than blended with a fabricated zero history. Busy-time ratios use full-width division because real windows overflow a 64-bit nanosecond multiplication.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.7 requires decayed utilization for frequency choice but defines neither the decay nor its rate. The work-interval estimator family is the existing in-spec analog; adopting the first sample directly avoids under-provisioning frequency for several windows after boot or cluster reactivation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 666, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

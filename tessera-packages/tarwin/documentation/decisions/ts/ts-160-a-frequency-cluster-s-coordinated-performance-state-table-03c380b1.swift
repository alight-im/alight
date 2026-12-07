import DocKit

/// DocKit conversion of `TS-160` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-160 — A frequency cluster's coordinated performance-state table is the exact intersection of…", path: "tarwin/decisions/ts/ts-160-a-frequency-cluster-s-coordinated-performance-state-table-03c380b1")
enum DecisionTS160AFrequencyClusterSCoordinatedPerformance03C380B1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A frequency cluster's coordinated performance-state table is the exact intersection of its members' firmware frequencies, validated as one machine model at boot: capacity normalization reuses tarwin-sched's exact integer model, per-state energy cost is the exact capacity-weighted power ratio rounded upward, and a cluster with no common frequency, duplicate or degenerate firmware states fails the whole model rather than coordinating partially. Thermal reaction applies the frequency ceiling before installing Background/Utility/UserInitiated runtime caps on escalation and keeps the same order on recovery, and the platform's thermal ladder is validated as one monotonic object (frequency ceilings never rising, class caps never loosening with worse pressure, Background never looser than Utility nor Utility than UserInitiated inside a rung, nominal completely unconstrained).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 12.6, 12.7 and 26.4 require the capacity/energy model, per-cluster frequency coordination and the thermal protection order but give neither the composition rule for differing member tables nor the validation shape of the platform thermal policy. Intersection is the only truthful coordinated table because the hardware applies one frequency to the whole cluster; upward rounding of energy never makes a state look cheaper than firmware evidence; validating the ladder as one object prevents a malformed platform table from inverting section 26.4's protection order. Frequency before class caps is the spec's own escalation sequence, and reusing it on recovery can never exceed what the old thermal permissions allowed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3038, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

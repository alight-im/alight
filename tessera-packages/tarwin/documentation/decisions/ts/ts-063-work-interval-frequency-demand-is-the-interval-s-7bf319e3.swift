import DocKit

/// DocKit conversion of `TS-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-063 — Work-interval frequency demand is the interval's shared normalized member demand when…", path: "tarwin/decisions/ts/ts-063-work-interval-frequency-demand-is-the-interval-s-7bf319e3")
enum DecisionTS063WorkIntervalFrequencyDemandIsThe7BF319E3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Work-interval frequency demand is the interval's shared normalized member demand when at least one member occupies the selected cluster, and zero when none does. `WorkInterval` converts reference-capacity demand to parts per billion by dividing by its reference capacity and rounding upward. Multiple concurrent intervals are combined by their owner as a maximum before the governor update.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.7 requires scaling cluster frequency by work-interval deadlines but does not define unit conversion or aggregation. Every member of one interval has the same remaining group estimate and deadline, so member demands cannot differ; finding one resident member is sufficient and summing would provision the same work once per participant. Members outside the cluster cannot consume that cluster's frequency, while an unknown member is simply nonresident in this observational path. Normalizing to ppb matches the frequency-point contract.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1220, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `TS-082` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-082 — Frequency-governor updates are transactional across utilization decay and…", path: "tarwin/decisions/ts/ts-082-frequency-governor-updates-are-transactional-across-222eee53")
enum DecisionTS082FrequencyGovernorUpdatesAreTransactionalAcross222EEE53 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Frequency-governor updates are transactional across utilization decay and operating-point selection: the candidate window is blended into a copy, frequency demand and the thermal-surviving point are computed from that copy, and both utilization history and the selected point commit only after a valid point exists. Measurement snapshots are observations and need not roll back after a later table failure, but governor state never partially advances.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.7 requires frequency selection from decayed utilization under thermal limits but does not define failure atomicity. Committing utilization before discovering that no operating point survives would erase genuine load history because of a transient or malformed table input, making subsequent frequency decisions depend on error handling rather than execution. Transactional commit is the narrow fail-closed rule; consumed measurement windows remain valid observations because they do not themselves alter the governor.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1443, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

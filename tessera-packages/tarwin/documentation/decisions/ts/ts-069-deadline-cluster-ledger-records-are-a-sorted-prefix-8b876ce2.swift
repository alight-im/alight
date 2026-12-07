import DocKit

/// DocKit conversion of `TS-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-069 — Deadline-cluster ledger records are a sorted prefix in caller-owned storage.", path: "tarwin/decisions/ts/ts-069-deadline-cluster-ledger-records-are-a-sorted-prefix-8b876ce2")
enum DecisionTS069DeadlineClusterLedgerRecordsAreA8B876CE2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Deadline-cluster ledger records are a sorted prefix in caller-owned storage. Platform cluster insertion uses binary search plus a one-time shift; admission, replacement, release and migration lookup are binary and never scan unrelated clusters.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.3 requires cluster admission accounting but does not specify its index. Scheduler operations run on wake, creation and migration paths, so Tarwin's performance rule forbids making each one proportional to the number of clusters in the machine. Shifting is confined to rare topology enumeration, while the hot operations reuse storage the platform already pins.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1430, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `TS-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-026 — Cluster-wide deadline admission is accounted in a DeadlineClusterLedger with one…", path: "tarwin/decisions/ts/ts-026-cluster-wide-deadline-admission-is-accounted-in-a-290a6e9f")
enum DecisionTS026ClusterWideDeadlineAdmissionIsAccounted290A6E9F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Cluster-wide deadline admission is accounted in a DeadlineClusterLedger with one caller-pinned slot per cluster; cluster identity UInt32.max is the empty sentinel. Cluster capacity is fixed for the ledger lifetime, migration moves a reservation with the destination 90% capacity check before the source debit, and the job cap is not rechecked on a move because job totals do not change when a thread migrates.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 12.3 caps admitted deadline utilization per CPU cluster at 90% but does not say how migration interacts with the cap. Rechecking the job cap on a move would double-count the moving reservation; a failed move must leave both clusters unchanged because a half-moved reservation cannot be represented.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 837, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

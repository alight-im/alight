import DocKit

/// DocKit conversion of `TS-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-046 — SMP reclassification commits queue and cluster-ledger accounting before redispatching…", path: "tarwin/decisions/ts/ts-046-smp-reclassification-commits-queue-and-cluster-ledger-8d7afb5f")
enum DecisionTS046SmpReclassificationCommitsQueueAndCluster8D7AFB5F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        SMP reclassification commits queue and cluster-ledger accounting before redispatching, and realtime revocation uses the same queue-repay-then-ledger-release order as teardown. The mutation outcome carries the resulting machine transition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.2 requires higher-class runnable work to run before lower-class work, while section 12.3 does not define live reclassification ordering. Redispatch only after exact accounting prevents both an unaccounted realtime switch and a demoted thread continuing past its replacement budget; queue-first revocation prevents a ledger release while queue state still owns the reservation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 872, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

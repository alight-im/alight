import DocKit

/// DocKit conversion of `MM-147` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-147 — Small-heap slabs join intrusive pending and draining batch lists exactly when their…", path: "tarwin/decisions/mm/mm-147-small-heap-slabs-join-intrusive-pending-and-draining-a9be4d49")
enum DecisionMM147SmallHeapSlabsJoinIntrusivePendingA9BE4D49 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Small-heap slabs join intrusive pending and draining batch lists exactly when their non-MTE quarantine bitsets become nonzero; beginning and completing a batch consume only those list heads. Batch visit counters are diagnostic evidence for fixed-scale conformance.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.2 requires bounded quarantine before small-slot reuse, while Tarwin's performance rule forbids batch work proportional to unrelated provisioned zones. §8.2 forbids implicit allocation, so batch membership lives in fixed slab metadata. A slab can be in both lists during overlapping generations because pending belongs to the next batch while draining belongs to the in-flight batch.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1236, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

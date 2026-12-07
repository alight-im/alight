import DocKit

/// DocKit conversion of `TS-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-034 — Ready-thread balancing migrations move quiesced machine-frame ownership before queue…", path: "tarwin/decisions/ts/ts-034-ready-thread-balancing-migrations-move-quiesced-machine-e6983d7f")
enum DecisionTS034ReadyThreadBalancingMigrationsMoveQuiescedE6983D7F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ready-thread balancing migrations move quiesced machine-frame ownership before queue export, using the same rollback ordering as sleeping wake migration. A ready frame is not live on the source CPU, but it remains architecture-owned state rather than part of the run-queue snapshot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TS-018 excludes machine frames from the migration value without making them CPU-independent. Moving ownership before export is the only ordering in which a destination dispatch cannot observe queue state whose frame is still owned by the source.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 675, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

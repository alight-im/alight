import DocKit

/// DocKit conversion of `VM-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-002 — Bind a migration to an epoch; freeze CPUs/input/DMA before final capture and fence the…", path: "tarwin/decisions/vm/vm-002-bind-a-migration-to-an-epoch-freeze-cpus-ea61f961")
enum DecisionVM002BindAMigrationToAnEpochEA61F961 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Bind a migration to an epoch; freeze CPUs/input/DMA before final capture and fence the source before durable ownership changes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A lost commit acknowledgement must not create two live machines.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 323, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

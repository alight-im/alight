import DocKit

/// DocKit conversion of `UP-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-009 — Each process holds a generation-checked binding to the snapshot it started from.", path: "tarwin/decisions/up/up-009-each-process-holds-a-generation-checked-binding-to-4802cf85")
enum DecisionUP009EachProcessHoldsAGenerationChecked4802CF85 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Each process holds a generation-checked binding to the snapshot it started from. A superseded snapshot is retired when its last binding is released, and immediately when it has none at activation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.2: running applications continue on the old snapshot until their next launch and the old snapshot is retired when no process uses it. Generations stop a stale binding from addressing a reused entry.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2095, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `PN-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-010 — A panic raised on the owning CPU inside the panic sequence does not retry the stage…", path: "tarwin/decisions/pn/pn-010-a-panic-raised-on-the-owning-cpu-inside-e572a600")
enum DecisionPN010APanicRaisedOnTheOwningE572A600 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A panic raised on the owning CPU inside the panic sequence does not retry the stage that was running: the sequence continues with the next stage under the first cause, and a failure while resetting halts. The one exception is the stage that stops the other CPUs, which is run once more without the steps that precede the stop request. Stages only move forward.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Retrying a stage that faulted would loop; skipping it guarantees progress towards the reset. Leaving the other CPUs running would let them keep damaging state and writing storage, so that stage gets one more attempt.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2774, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

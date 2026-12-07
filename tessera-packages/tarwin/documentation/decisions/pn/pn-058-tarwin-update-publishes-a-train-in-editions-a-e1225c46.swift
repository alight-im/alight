import DocKit

/// DocKit conversion of `PN-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-058 — tarwin-update publishes a train in editions (a delta from a held snapshot, or the whole…", path: "tarwin/decisions/pn/pn-058-tarwin-update-publishes-a-train-in-editions-a-e1225c46")
enum DecisionPN058TarwinUpdatePublishesATrainInE1225C46 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-update` publishes a train in editions (a delta from a held snapshot, or the whole system image) and its transport is told which is asked for. Recovery restores and reinstalls from the whole image only (`TrainDownload.advance(transport:authority:restoring:chunk:)`), so a `SlotTrainSource` holds each slot's train in that one edition: asked for any other, the transport `recoverSlots` makes of it serves a manifest that ends at once, as an unpublished edition does. The two refusals the editions add are reported on the link as download reasons 9 (the train's system image is not the edition asked for) and 10 (the slot's system image is in use) and install codes 22 and 23; reasons 9 and 10 name no artifact.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A recovery host has one train per slot on disk; offering deltas there would need the device to hold the snapshot a delta extends, which is what recovery cannot assume.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2822, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

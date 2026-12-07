import DocKit

/// DocKit conversion of `ST-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-052 — PortBlockQueue reserves a block operation's completion-port operation itself…", path: "tarwin/decisions/st/st-052-portblockqueue-reserves-a-block-operation-s-completion-296c0bb4")
enum DecisionST052PortblockqueueReservesABlockOperationS296C0BB4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PortBlockQueue` reserves a block operation's completion-port operation itself (`BlockReservation`), passing the block operation's ID as the port operation's attachment. `cancel(port:operation:)` resolves the attachment through the scheduler's ID index and then requires the stored token to equal the whole presented token on the same port.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The port's cancellation callback hands back a `PortOperation`, whose index and serial are private to the port; without an attachment the queue could find the slot only by reading the slab, which costs the pending limit per cancel. `TarwinIoCompletion.IoReservation` reserves without an attachment, so the block layer holds the same retain, reserve, finish and release sequence with one. The attachment is a lookup hint only: a token of a released operation, or of another port, fails the comparison.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1659, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `PD-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-010 — A stall, transaction error or babble halts a non-control endpoint until the class…", path: "tarwin/decisions/pd/pd-010-a-stall-transaction-error-or-babble-halts-a-dbf44d2d")
enum DecisionPD010AStallTransactionErrorOrBabbleDBF44D2D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A stall, transaction error or babble halts a non-control endpoint until the class driver calls `clearHalt` (Reset Endpoint, Set TR Dequeue past everything queued, CLEAR_FEATURE(ENDPOINT_HALT)); transfers queued behind the failed one complete as cancelled. The default control endpoint recovers by itself on the next request. Removal completes every transfer in flight with `deviceRemoved`, in submission order, children before their hub.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The `UsbDevice` family leaves error recovery open. Only the class driver knows whether queued data is still meaningful after an error, so nothing is replayed behind its back; a control stall is a per-request answer, not a state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2326, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

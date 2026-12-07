import DocKit

/// DocKit conversion of `NET-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-045 — The interface transmit queue keeps its indexes inside the two slabs it is given…", path: "tarwin/decisions/net/net-045-the-interface-transmit-queue-keeps-its-indexes-inside-49f6ec63")
enum DecisionNET045TheInterfaceTransmitQueueKeepsIts49F6EC63 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The interface transmit queue keeps its indexes inside the two slabs it is given: released packet and flow slots are listed, flows are found by a hash of (process, flow) and packets by a hash of their key (chains through the slab cells), and each flow's FIFO head sits in one of three binary heaps stored in the flow slab: not yet due (by departure time), due, and due `Background` (both by finish tag, then key). A dispatch moves the heads that came due and takes one heap top; a clock that steps back returns heads no longer due to the waiting heap. `nextDeparture` is the earliest head's departure time while no head is due and a time no later than it once some are.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec fixes the order (fair between flows, paced by departure time, `Background` yielding) and not the structure. The earlier queue scanned both slabs for every packet, so the cost of one packet grew with the queue's capacity; with the indexes it is logarithmic in the flows that have a packet waiting and independent of the slab sizes (`InterfaceTxScaleTests` checks the order against the plain scan and measures the cost at 100,000 waiting flows). A wake deadline only has to be early enough, so the due heads need no second ordering by time.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        21.5
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1948, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}

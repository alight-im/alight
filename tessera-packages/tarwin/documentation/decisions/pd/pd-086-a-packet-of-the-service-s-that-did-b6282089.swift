import DocKit

/// DocKit conversion of `PD-086` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-086 — A packet of the service's that did not reach the controller (the control or bulk…", path: "tarwin/decisions/pd/pd-086-a-packet-of-the-service-s-that-did-b6282089")
enum DecisionPD086APacketOfTheServiceSB6282089 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A packet of the service's that did not reach the controller (the control or bulk transfer failed, the packet is longer than the transport said it takes, or the device left) is reported on the stream as a loss of its kind, in the order sent within the kind, and counted; the transport goes on with the next packet. Records that are no part of a well-formed packet (an unknown kind, an event from the service, a run that changes kind, ends short of its header's length or runs past it) are dropped and counted, without a report. Data taken off the bus by a suspend before the controller acknowledged all of it is sent again from the first byte the controller did not take, before anything newer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        HCI has no acknowledgement of its own for a command the controller never received, so only the transport can tell the service that no Command Status or Command Complete is coming; the service owns the retry and the flow-control accounting.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2582, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `PD-077` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-077 — SERIAL_STATE notifications are reassembled across packets; other notifications are ignored.", path: "tarwin/decisions/pd/pd-077-serial-state-notifications-are-reassembled-across-packets-01add678")
enum DecisionPD077SerialStateNotificationsAreReassembledAcross01ADD678 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        SERIAL_STATE notifications are reassembled across packets; other notifications are ignored. Signals the client has not read are folded into one event: the newest levels (carrier, data set ready) and the union of the occurrences (break, ring, framing, parity, overrun), each receive error also counted. An endpoint error is cleared (CLEAR_FEATURE halt) and retried; an endpoint that keeps failing without a good transfer in between ends the function. The function is suspended with no remote wake armed. A class control request the device never answers stays outstanding after bring-up, because a `UsbDevice` ring session has no time limit on control requests and an interface-scoped session may not cancel endpoint 0; the node driver's bring-up budget covers start.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Level signals are states and the others are events, so folding loses nothing a client can act on. The control time limit is the USB core's to give all class drivers.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocMarkdown(#"""
        §5.3, §19; DeviceKit.md 10.2; CDC PSTN 1.2 6.5.4
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2573, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}

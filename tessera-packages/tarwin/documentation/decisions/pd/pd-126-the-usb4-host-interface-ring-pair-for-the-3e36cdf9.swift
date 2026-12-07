import DocKit

/// DocKit conversion of `PD-126` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-126 — The USB4 host-interface ring pair for the control channel runs polled with completion…", path: "tarwin/decisions/pd/pd-126-the-usb4-host-interface-ring-pair-for-the-3e36cdf9")
enum DecisionPD126TheUsb4HostInterfaceRingPair3E36CDF9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The USB4 host-interface ring pair for the control channel runs polled with completion flags rather than interrupt moderation: the driver posts receive frames once at start (sixteen 256-byte frames carved from one DMA page, enough for the wire's largest control frame) and reposts each as it is consumed, transmit frames come from a second page, and both descriptor arrays live in the slot's DMA domain. The receive doorbell is the driver's posted position in the low half of the ring entry's index register, the transmit doorbell the producer position in the high half; completion is the descriptor's completed bit, and any descriptor state the interface reports is validated against what the driver posted before it is believed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The NHI ring registers interleave producer and consumer positions in one 32-bit register per direction, and the driver never reads back positions it wrote itself, so untrusted hardware cannot move the driver's indices. Fixed-size frame slots keep every allocation bounded and freed in order, which Tarwin.md section 19.5 expects of driver rings. Polling in `service` matches the rest of the drivers in this tree: the interrupt only wakes the loop. `ChannelTests` exercises the full ring path through the simulated interface, including hostile corruption and a silent fabric.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2831, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

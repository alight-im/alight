import DocKit

/// DocKit conversion of `PD-087` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-087 — UsbBluetoothDriver recovers packet boundaries from the headers (event: 2 + length byte…", path: "tarwin/decisions/pd/pd-087-usbbluetoothdriver-recovers-packet-boundaries-from-the-2e3cc65c")
enum DecisionPD087UsbbluetoothdriverRecoversPacketBoundariesFromThe2E3CC65C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `UsbBluetoothDriver` recovers packet boundaries from the headers (event: 2 + length byte; data: 4 + 16-bit length), never from where a transfer ended, so several packets in one transfer and one packet over several are both read. It keeps one transfer of one packet's size on the interrupt endpoint, since an event that fills its last packet is followed by nothing that would end a longer transfer, and several transfers of a whole number of packets on bulk IN. A receive transfer that ended a packet stays off the bus until the service has taken that packet, so a service that does not read stops the controller rather than lose anything. When a receive transfer fails (other than by being cancelled) the bytes of the unfinished packet are discarded and counted: where the next packet begins is no longer known from them. One command is on the default endpoint at a time and one data packet is one bulk OUT transfer, with no zero-length packet after it (`UsbDevice` ring transfers have none).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Bluetooth Core Vol 4 Part B leaves the host to reassemble by the HCI length fields and says nothing about backpressure or about resynchronising after a transfer error.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2583, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

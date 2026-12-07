import DocKit

/// DocKit conversion of `PD-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-016 — An isochronous transfer is a list of packets, one per service interval, each its own…", path: "tarwin/decisions/pd/pd-016-an-isochronous-transfer-is-a-list-of-packets-c588f188")
enum DecisionPD016AnIsochronousTransferIsAListC588F188 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An isochronous transfer is a list of packets, one per service interval, each its own transfer descriptor scheduled as soon as possible after the one before; at most 128 packets per transfer, each no larger than the endpoint's payload per interval. Every packet has its own outcome and none is retried: a packet whose interval passed is `missed` (also when the controller reports a later packet without having reported it), and the transfer's own status says only whether it ran (`completed`), was `cancelled` or lost its device, while `transferred` sums what moved. Isochronous endpoints never halt; a ring underrun or overrun is not an error. Packets the controller has not reported when the stream stops are resolved by `cancel` or by leaving the interface setting.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §10.2 requires isochronous transfers through the `UsbDevice` family and says no more. USB 2.0 §5.6 gives isochronous data no handshake or retry, so a per-packet result is the only truthful completion; xHCI §4.10.3.2 reports missed service by naming a later descriptor. Starting packets at exact frames would need the class driver to track the controller's frame index, which the family does not expose.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2332, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `PD-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-058 — Bring-up of a CDC network function: the hardware address is read from the string…", path: "tarwin/decisions/pd/pd-058-bring-up-of-a-cdc-network-function-the-d0fc09e1")
enum DecisionPD058BringUpOfACdcNetworkD0FC09E1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Bring-up of a CDC network function: the hardware address is read from the string descriptor the Ethernet Networking descriptor names, in the device's first language, and has to be twelve hexadecimal digits of an individual, non-zero address, or the function is refused (no address is invented). The data interface is put in its endpoint-less setting first when it has one, which resets the function; NCM parameters are then read (`GET_NTB_PARAMETERS`; refused without the 16-bit format or with an alignment no block satisfies), the function is told to keep its blocks to a lane with `SET_NTB_INPUT_SIZE` when its own maximum is larger, and its frame size is set with `SET_MAX_DATAGRAM_SIZE` when it has the request (a refusal is accepted). The frame-carrying setting is then selected and the packet filter set (directed, broadcast and all multicast; a refusal is accepted, and an NCM function without the capability is not asked). The interface's largest frame is the descriptor's `wMaxSegmentSize`; a function whose largest frame is below 1294 bytes (IPv6's minimum packet and an Ethernet header) is refused. A function with no notification endpoint is taken to be connected; one with it is down until it says otherwise.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The class specifications give the requests but not an order or what to do on refusal; this is the order NCM 7.2 permits (parameters only while the data interface is idle) and the refusals real adapters produce.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2509, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

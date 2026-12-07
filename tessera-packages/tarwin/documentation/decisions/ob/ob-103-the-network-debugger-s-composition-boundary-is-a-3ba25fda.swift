import DocKit

/// DocKit conversion of `OB-103` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-103 — The network debugger's composition boundary is a set of free functions over four…", path: "tarwin/decisions/ob/ob-103-the-network-debugger-s-composition-boundary-is-a-3ba25fda")
enum DecisionOB103TheNetworkDebuggerSCompositionBoundary3BA25FDA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The network debugger's composition boundary is a set of free functions over four separately pinned values: `DebugNetworkEndpoint`, `DebugTransport`, the TCP output stream and fixed 4,096-byte packet scratch. `receiveDebugNetworkTransportFrame` is the only wiring between TCP and the remote-protocol byte pump: connection attempts use the composition's verified-debug and exclusive-transport facts, input bytes dispatch in TCP order, protocol output enters the TCP stream, peer close/reset disconnects the byte pump, and protocol detach starts TCP close after the detach reply has been queued even when the whole exchange arrives in the handshake's first data segment. `pollDebugNetworkTransport` owns retransmission/output polling and `machineStoppedDebugNetworkTransport` publishes asynchronous stop replies into the same stream.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires one debugger protocol over the network but does not prescribe how the transport-independent byte pump and polled TCP endpoint meet. Leaving the wiring to each composition would duplicate the fixed packet-scratch size, the connect/disconnect ordering and the subtle detach rule that TCP output must drain before FIN; those are correctness invariants, not policy. Free functions keep ownership explicit in Embedded Swift: no closure, machine state, endpoint, transport or scratch buffer is captured in an allocated object, and the architecture composition still supplies registers, memory, CPU stopping and the NIC. The fixed scratch size is already the byte pump's contract boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3080, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `OB-102` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-102 — The debug network transport is one fixed-port, one-connection, stop-and-wait TCP…", path: "tarwin/decisions/ob/ob-102-the-debug-network-transport-is-one-fixed-port-fad27760")
enum DecisionOB102TheDebugNetworkTransportIsOneFAD27760 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The debug network transport is one fixed-port, one-connection, stop-and-wait TCP endpoint over OB-101's wire forms, with every emitted Ethernet frame padded explicitly to the 60-byte medium minimum. The composition supplies the local Ethernet/IPv4 address, port, initial sequence number and retransmission deadline. One sequence-consuming frame is kept in fixed storage and retransmitted unchanged at most eight times; further silence discards undelivered output and resets rather than leaving a half-usable debugger byte stream. TCP input is accepted only exactly at the next sequence number, with no reassembly storage; duplicates and out-of-order segments are acknowledged without redelivery. The peer's nonzero SYN MSS is honored up to the endpoint's 1,460-byte frame payload, with the TCP default of 536 otherwise. Because the SYN+ACK carries no options, timestamp, window-scale, SACK, urgent data or any option use after the SYN is refused. Debugger output waits in a fixed 8,192-byte erasing ring; overflow resets rather than truncating a reply. A peer FIN is acknowledged while already produced output drains before the endpoint's FIN, a peer RST is never answered with another RST, and returning to listen discards connection output state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires the GDB remote protocol over a network but does not define TCP loss recovery, option handling, connection lifetime or buffering. A full TCP implementation would need reassembly and retransmission storage that a stopped-machine debugger cannot allocate or prove bounded. Stop-and-wait matches the synchronous request/reply shape of the remote protocol: it preserves exactly ordered stream bytes with one fixed frame of recovery state and bounded polling work. Refusing unnegotiated options and non-next input is canonical rather than partial interpretation, while duplicate acknowledgements give the peer the information needed to retransmit. The output ring is larger than the debugger's largest reply (a 1,024-byte memory read expands to 2,048 hex bytes plus packet framing) with room for protocol acknowledgements and small adjacent replies; erasing consumed bytes keeps kernel memory read by the debugger from being reused as later packet padding. These choices are transport policy only: the verified-debug, all-CPU-stop and release-image rules remain in `DebugTransport` and the image composition.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3079, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `OB-123` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-123 — No-acknowledgement mode is a transport fact, not a debugger preference.", path: "tarwin/decisions/ob/ob-123-no-acknowledgement-mode-is-a-transport-fact-not-075b84e7")
enum DecisionOB123NoAcknowledgementModeIsATransport075B84E7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        No-acknowledgement mode is a transport fact, not a debugger preference. `DebugTransport.connect` takes whether the composition's byte stream already delivers ordered bytes reliably; the network endpoint and network-device compositions pass true for their TCP stream, the 16550 serial composition passes false, and a new connection always begins with acknowledgements on. Only a reliable transport advertises `QStartNoAckMode+` in `qSupported` or accepts exact `QStartNoAckMode`: the request packet is still positively acknowledged, its `OK` is emitted under the old mode, and only then does the byte pump suppress later `+`/`-` bytes. Checksum framing still gates dispatch; a damaged packet in no-acknowledgement mode is dropped without machine access. GDB's final acknowledgement of the `OK` remains inert packetless input, detach and close reset the mode, and there is no packet to re-enable acknowledgements inside the connection.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 allows the same stub over a serial line or a network, while the remote protocol makes acknowledgement suppression exact only after explicit negotiation and useful only where the underlying stream is reliable. Before this decision the stub always paid an acknowledgement round trip for every command even over TCP, yet simply implementing the packet unconditionally would have let a serial debugger disable the only loss recovery the wire had. Carrying reliability through the composition boundary preserves both halves of the protocol contract: high-latency network debugging avoids redundant acknowledgements after negotiation, while serial keeps them and answers the negotiation with the protocol's unsupported empty reply. The transition point matters as much as the feature bit: acknowledgements may stop only after the `OK` response, never before it, and connection close is the only way back to the protocol's default state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3127, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

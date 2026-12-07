import DocKit

/// DocKit conversion of `NET-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-047 — A datagram sender gives a packet's transmit time through bit 2 of the send flags (value…", path: "tarwin/decisions/net/net-047-a-datagram-sender-gives-a-packet-s-transmit-8e7dc6e1")
enum DecisionNET047ADatagramSenderGivesAPacket8E7DC6E1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A datagram sender gives a packet's transmit time through bit 2 of the send flags (value 4) on `Endpoint.send`, `Endpoint.sendTo` and each message of `Endpoint.sendMany`: the first buffer of that message is then exactly eight bytes holding the time, little-endian nanoseconds on the monotonic clock, and is not sent. The packet leaves no earlier than that time and no earlier than the flow's own pacing allows; the flow's pacing counts on from it, so packets of one flow keep the order they were sent in. Zero or a time already past asks for nothing. A time more than ten seconds ahead (`NetPump.transmitTimeHorizon`), the flag together with `More`, and a message whose first buffer is not eight readable bytes are invalid arguments; the flag on a stream or raw endpoint is `Unsupported`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21.5 has QUIC in user space pace through a per-packet transmit time, but the interface section 21.2 refers to has nowhere to carry one: `Datagram` is 56 bytes with no spare field and `sendTo` takes buffers, an address and flags (spec-audit open question 16). A leading buffer keeps every record layout as LibTessera defines it and gives each message of a batch its own time, which a per-endpoint option could not. The horizon bounds how long a held packet occupies the interface queue and keeps a referenced sender's pages pinned. A corked message has no single departure, and a stream's departures belong to its congestion control.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1950, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

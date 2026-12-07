import DocKit

/// DocKit conversion of `NET-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-054 — The MPTCP connection-level data planes are MpSendStream and MpReceiveStream, values…", path: "tarwin/decisions/net/net-054-the-mptcp-connection-level-data-planes-are-mpsendstream-86047e0a")
enum DecisionNET054TheMptcpConnectionLevelDataPlanes86047E0A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The MPTCP connection-level data planes are `MpSendStream` and `MpReceiveStream`, values over storage their owner supplies. Send: unfreed bytes sit in a ring of `capacity` bytes; a write is taken whole or refused; each issued chunk is three words in a list kept in data-sequence order (found by binary search; `maxChunks` bounds it and scheduling stops when it is full), and unassigned data is a list of ranges. A scheduled chunk ends at the ring's end, so its payload is one view of the ring. Settling looks at the chunks it frees and at most two more; a subflow's failure is one pass. `chunkSubflowAcknowledged` returns the payload newly acknowledged, so a scheduler needs no table of chunk sizes. Receive: the ring stands for the `capacity` connection positions after the next expected one and at most `maxRuns` runs of them are held. In-order payload is delivered from the caller's bytes and does not pass through the ring; payload ahead is held only when all of it lies in the ring and a run is free, and is otherwise dropped whole, never data-acknowledged. Nothing is delivered after the DATA_FIN, data past a recorded DATA_FIN is dropped, and a DATA_FIN is taken wherever no held byte lies past it (also on a mapping whose payload is all duplicate). The end of the written stream is one past the DATA_FIN's own position, so nothing counts as unacknowledged once the DATA_FIN is data-acknowledged. `MpSendPlane` and `MpReceivePlane` are the growing forms.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §21.1 mandates MPTCP (RFC 8684) and says nothing of how its connection-level data is stored. Fixed storage makes memory per connection a number the owner chose, which the kernel profile requires (NET-036); refusing a write or a chunk hands the pressure to the caller, who already handles a full send buffer. Dropping what does not fit whole keeps the held runs few and is safe because the peer resends whatever was not data-acknowledged (RFC 8684 §3.3). The old end-of-stream sum counted the DATA_FIN twice after it was freed, so the retransmission policy of RFC 8684 §3.3.6 kept seeing unsettled data on a closed stream.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        21.1, 8.2, 36
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1957, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}

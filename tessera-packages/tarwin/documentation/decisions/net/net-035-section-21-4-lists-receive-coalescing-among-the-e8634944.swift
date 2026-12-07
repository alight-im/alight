import DocKit

/// DocKit conversion of `NET-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-035 — Section 21.4 lists receive coalescing among the driver offloads and does not say how a…", path: "tarwin/decisions/net/net-035-section-21-4-lists-receive-coalescing-among-the-e8634944")
enum DecisionNET035Section214ListsReceiveCoalescingE8634944 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 21.4 lists receive coalescing among the driver offloads and does not say how a merged TCP frame is reported or consumed. tarwin-net fixes it as the receive mirror of a segmentation transmit frame: a receive completion with the receive-coalescing and TCP-segmentation bits, the first merged segment's IP and TCP headers (length fields describing that one segment, the convention UDP trains already use) over the merged payload, and `segmentSize` the payload bytes of every merged segment but the last. The worker restates the IP length over the whole frame (`tcpTrainPacket`) and gives it to the connection once, as one segment, so demux, option parsing, receive queueing and the acknowledgment decision are paid once per run; the segment carries how many wire segments it stands for, so a train of two or more is acknowledged at once under the every-second-segment rule. The merged per-segment checksums no longer exist, so a train is accepted only on an interface generation that negotiated both receive coalescing and checksum offload and only with the checksum bit reported; any other train drops and the peer's retransmission recovers it. A train never carries SYN, FIN or RST, is never a fragment and is never longer than an IP packet can state. A coalescing bit without a segmentation bit names nothing that was merged: it is an invalid ring entry and the worker drops it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The offload saves per-segment work only if the stack does not undo it; re-splitting (what the UDP path must do, because datagram boundaries are data) would keep the cost and add copies, and TCP has no boundaries to preserve. Requiring the checksum report keeps the rule that no byte reaches a stream unverified.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        21.4, 21.1
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1938, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}

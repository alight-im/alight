import DocKit

/// DocKit conversion of `NET-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-029 — A stream send span at or above NetWorker.streamReferenceThreshold is transmitted from…", path: "tarwin/decisions/net/net-029-a-stream-send-span-at-or-above-networker-85dda4d9")
enum DecisionNET029AStreamSendSpanAtOr85DDA4D9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A stream send span at or above `NetWorker.streamReferenceThreshold` is transmitted from the caller's memory when the caller context can pin transmit memory. The connection queues the span as a range of a source (`TcpReference`) in the same ordered output queue as copied bytes; each segment, TSO superframe and retransmission is one scatter packet of a kernel-built header and the pinned range, through the existing `pinTransmit`/`NetTxBridge.publishReferenced` path. With checksum or segmentation offload the header carries the usual seed; otherwise the stream leaves the header sum in the checksum field and the worker adds the payload sum computed in place. The send operation completes when the peer has acknowledged every referenced byte, and fails if the connection gives them up. A whole span is admitted when the send buffer has any room and then counts against it. Loopback, tunnel-routed and filtered egress and interfaces without a transmit bridge read the range into an ordinary packet; multipath sessions and unestablished connections copy at submit. Cancelling the operation or closing the endpoint makes the stream copy the bytes it still needs once; if they cannot be read the connection is reset.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §21.2 requires large sends to pin pages and transmit without copying and does not say how a stream keeps data it may retransmit. Completing at acknowledgment keeps the §2.4 rule that caller memory stays valid until completion as the only retention contract, so `EndpointCallContext` gains no requirement. Copying on cancel is the safest choice: bytes already accepted into the stream cannot be withdrawn without corrupting it, and reading caller memory after the completion is forbidden. The threshold keeps small writes on the copy path, where a pin per segment costs more than the copy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1932, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

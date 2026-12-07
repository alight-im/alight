import DocKit

/// DocKit conversion of `EX-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-047 — Datagram EndpointInfo byte counters use the same application-payload discipline as…", path: "tarwin/decisions/ex/ex-047-datagram-endpointinfo-byte-counters-use-the-same-822f3701")
enum DecisionEX047DatagramEndpointinfoByteCountersUseThe822F3701 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Datagram EndpointInfo byte counters use the same application-payload discipline as streams. bytesSent counts payload accepted by successful endpoint send operations, including each accepted SendFlags.More fragment once even while corked; it never counts retransmission or wire encapsulation because UDP has neither at the endpoint. bytesReceived counts bytes copied by successful non-peek receive operations, so truncation counts copied bytes rather than discarded tail bytes. Admission to the mailbox, peeking, close-time drops and failed copies count nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §15.2 names the counters but does not define datagram truncation, peek or cork interaction. Stream counters already use accepted/delivered application payload; applying the same ownership point keeps one cross-protocol meaning and prevents queue drops or inspection from being reported as application traffic.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 738, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

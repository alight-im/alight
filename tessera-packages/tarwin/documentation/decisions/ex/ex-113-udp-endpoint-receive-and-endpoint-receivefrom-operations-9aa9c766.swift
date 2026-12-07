import DocKit

/// DocKit conversion of `EX-113` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-113 — UDP Endpoint.receive and Endpoint.receiveFrom operations posted while no datagram is…", path: "tarwin/decisions/ex/ex-113-udp-endpoint-receive-and-endpoint-receivefrom-operations-9aa9c766")
enum DecisionEX113UdpEndpointReceiveAndEndpointReceivefrom9AA9C766 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        UDP Endpoint.receive and Endpoint.receiveFrom operations posted while no datagram is queued register one-shot scatter destinations in the endpoint mailbox. Input chooses the first registered buffer that carries the datagram whole, or the oldest when none fits; the validated payload copies straight from the wire slice through copyOutSlice, completion metadata follows in the serialized operation pass, and completions may therefore leave submission order. ReceiveBuffer remains the byte admission budget. Cancellation withdraws an unfilled registration; a copy fault consumes the datagram with an error; once input fills a registration that fill is committed even if an asynchronous ICMP error is also pending. Already queued datagrams, receiveMany, Peek and stream receives remain kernel-staged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.2 permits receives through buffers registered in advance but does not define the registration or ordering discipline. LibTessera §15 completes each operation by port key and defines no ordering among independent datagram receives, so capacity-fit selection avoids head-of-line truncation without reordering equally suitable buffers. Datagram reception is one-shot and a fault after partial user writes cannot honestly requeue bytes, while ReceiveBuffer remains an admission limit because silent loss behavior must not depend on whether a fast path was present.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 903, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

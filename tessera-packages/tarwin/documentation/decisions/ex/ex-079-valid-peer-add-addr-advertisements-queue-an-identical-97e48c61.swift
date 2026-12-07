import DocKit

/// DocKit conversion of `EX-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-079 — Valid peer ADD_ADDR advertisements queue an identical echo without an HMAC, retrying on…", path: "tarwin/decisions/ex/ex-079-valid-peer-add-addr-advertisements-queue-an-identical-97e48c61")
enum DecisionEX079ValidPeerAddAddrAdvertisementsQueue97E48C61 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Valid peer ADD_ADDR advertisements queue an identical echo without an HMAC, retrying on any live subflow after egress rejection; echoes and invalid proofs never elicit an echo. Multipath control ACKs use TCP SND.NXT and carry negotiated timestamps, omitting optional timestamp alignment NOPs when needed to fit an IPv6 advertisement.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 section 3.4.1 requires an echo for reliability. An ACK sent at SND.UNA can fall behind the peer's receive window after unacknowledged data arrives, and a peer using PAWS discards a control ACK without its negotiated timestamp.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 771, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

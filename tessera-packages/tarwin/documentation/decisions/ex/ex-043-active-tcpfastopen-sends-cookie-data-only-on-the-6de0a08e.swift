import DocKit

/// DocKit conversion of `EX-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-043 — Active TcpFastOpen sends cookie/data only on the original SYN.", path: "tarwin/decisions/ex/ex-043-active-tcpfastopen-sends-cookie-data-only-on-the-6de0a08e")
enum DecisionEX043ActiveTcpfastopenSendsCookieDataOnly6DE0A08E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Active TcpFastOpen sends cookie/data only on the original SYN. SYN retransmission omits both the Fast Open option and payload but preserves the original sequence-space allocation. The SYN/ACK may acknowledge the SYN alone, a prefix, or all SYN data; any unacknowledged suffix is transformed in place into the first post-handshake ACK-data flight, and new writes wait behind that fallback retransmission. Cookies learned from SYN/ACKs are exposed for composition-owned per-peer caching. On the passive side, a valid cookie promotes the connection immediately before the final ACK: accepted SYN bytes are readable at once, and the promoted connection — not listener half-open memory — owns SYN/ACK retransmission. Invalid or unpromotable cases keep the EX-042 ordinary-handshake fallback.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 7413 requires clients not to retransmit data in SYNs while preserving sequence space, requires unacknowledged SYN data to be retransmitted after the handshake, and permits a server to use validated data before the final ACK. Prefix transformation is the natural consequence of cumulative TCP acknowledgments; ownership transfer avoids duplicate SYN/ACK retransmission state and preserves the half-open memory bound.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 732, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

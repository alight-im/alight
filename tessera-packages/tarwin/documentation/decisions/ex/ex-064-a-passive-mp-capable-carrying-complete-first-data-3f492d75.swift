import DocKit

/// DocKit conversion of `EX-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-064 — A passive MP_CAPABLE carrying complete first data is validated using the negotiated…", path: "tarwin/decisions/ex/ex-064-a-passive-mp-capable-carrying-complete-first-data-3f492d75")
enum DecisionEX064APassiveMpCapableCarryingComplete3F492D75 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A passive MP_CAPABLE carrying complete first data is validated using the negotiated checksum and treated as the initial data mapping. If it arrives on the handshake-completing ACK, its mapping and bytes transfer into the session during automatic adoption. An incomplete mapping does not advance TCP receive sequence until mapping-spanning reassembly exists.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 §3.1 permits first data to carry MP_CAPABLE instead of DSS, including retransmission after a lost final ACK, and requires the receiver to acknowledge that mapping at data level. Dropping the mapping at listener promotion or acknowledging a partial unverified mapping loses data.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 756, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

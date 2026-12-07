import DocKit

/// DocKit conversion of `EX-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-063 — MP_CAPABLE's SYN occupies the initial data sequence number.", path: "tarwin/decisions/ex/ex-063-mp-capable-s-syn-occupies-the-initial-data-e8c918aa")
enum DecisionEX063MpCapableSSynOccupiesTheE8C918AA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        MP_CAPABLE's SYN occupies the initial data sequence number. Session send and receive planes, standalone mappings, and initial Data ACKs therefore begin at the key-derived IDSN plus one, using wrapping arithmetic. The raw key-derived IDSN remains available for session correlation and join arming.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 §3.1 explicitly assigns the first connection-level sequence position to the MP_CAPABLE SYN; mapping application payload at the raw IDSN is off by one and fails interoperability with conforming peers.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 755, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

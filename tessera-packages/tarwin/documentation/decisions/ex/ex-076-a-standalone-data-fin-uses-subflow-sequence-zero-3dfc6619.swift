import DocKit

/// DocKit conversion of `EX-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-076 — A standalone DATA_FIN uses subflow sequence zero in its DSS mapping and checksum…", path: "tarwin/decisions/ex/ex-076-a-standalone-data-fin-uses-subflow-sequence-zero-3dfc6619")
enum DecisionEX076AStandaloneDataFinUsesSubflow3DFC6619 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A standalone DATA_FIN uses subflow sequence zero in its DSS mapping and checksum, whether or not it shares a TCP FIN. An incoming standalone DATA_FIN with a nonzero subflow sequence is rejected without advancing the stream.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 section 3.3.3 explicitly requires zero subflow sequence and data-level length one when DATA_FIN is not attached to data; TCP FIN still consumes its own TCP sequence position independently.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 768, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

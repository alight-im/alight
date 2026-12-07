import DocKit

/// DocKit conversion of `EX-080` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-080 — A confirmed peer MP_CAPABLE C flag prevents active joins to the peer's initial observed…", path: "tarwin/decisions/ex/ex-080-a-confirmed-peer-mp-capable-c-flag-prevents-facc9db7")
enum DecisionEX080AConfirmedPeerMpCapableCFACC9DB7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A confirmed peer MP_CAPABLE C flag prevents active joins to the peer's initial observed source address and port for the life of the session, including after the initial subflow detaches; joins to other address/port pairs remain eligible.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 section 3.1 prohibits further subflows toward that source tuple, not toward all addresses or ports.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 772, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

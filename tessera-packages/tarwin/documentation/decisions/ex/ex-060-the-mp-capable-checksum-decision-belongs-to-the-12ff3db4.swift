import DocKit

/// DocKit conversion of `EX-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-060 — The MP_CAPABLE checksum decision belongs to the MPTCP session and is copied to every…", path: "tarwin/decisions/ex/ex-060-the-mp-capable-checksum-decision-belongs-to-the-12ff3db4")
enum DecisionEX060TheMpCapableChecksumDecisionBelongs12FF3DB4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The MP_CAPABLE checksum decision belongs to the MPTCP session and is copied to every active and passive MP_JOIN subflow when it is attached. An active first subflow can request checksum use explicitly.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 §3.1 makes checksumming a connection-wide decision, and §3.3.1 requires every later DSS mapping to follow that decision. Defaulting joined subflows independently to no checksum would omit required checksums and allow corrupted joined-subflow payload to bypass validation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 752, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

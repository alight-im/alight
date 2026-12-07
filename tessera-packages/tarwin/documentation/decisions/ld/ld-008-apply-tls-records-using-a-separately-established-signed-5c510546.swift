import DocKit

/// DocKit conversion of `LD-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-008 — Apply TLS records using a separately established signed TP-relative offset for the…", path: "tarwin/decisions/ld/ld-008-apply-tls-records-using-a-separately-established-signed-5c510546")
enum DecisionLD008ApplyTlsRecordsUsingASeparately5C510546 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Apply TLS records using a separately established signed TP-relative offset for the image's TLS block plus each validated symbol offset, rejecting signed overflow before any slot is written. The applier does not establish the process TLS layout.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 7.3 identifies symbol offsets within the template but delegates the process layout to TVISA section 19.2; separating layout authority from checked slot arithmetic avoids inventing an ABI layout.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 531, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

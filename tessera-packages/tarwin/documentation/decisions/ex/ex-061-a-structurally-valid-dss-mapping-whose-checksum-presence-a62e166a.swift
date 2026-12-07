import DocKit

/// DocKit conversion of `EX-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-061 — A structurally valid DSS mapping whose checksum presence contradicts MP_CAPABLE…", path: "tarwin/decisions/ex/ex-061-a-structurally-valid-dss-mapping-whose-checksum-presence-a62e166a")
enum DecisionEX061AStructurallyValidDssMappingWhoseA62E166A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A structurally valid DSS mapping whose checksum presence contradicts MP_CAPABLE negotiation is not acknowledged or delivered. The subflow stops accepting writes and session scheduling, unacknowledged data is reinjected on surviving subflows, and a permanent MP_TCPRST reason 1 is retained until the TCP RST is published.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 §3.3.1 requires a subflow RST for both missing negotiated checksums and unexpected checksums. Distinguishing a valid mapping under the opposite checksum layout from other malformed options avoids misclassifying unrelated truncation as a checksum-format violation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 753, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

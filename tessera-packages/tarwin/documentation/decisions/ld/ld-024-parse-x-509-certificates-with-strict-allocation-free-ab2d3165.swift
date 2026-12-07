import DocKit

/// DocKit conversion of `LD-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-024 — Parse X.509 certificates with strict, allocation-free DER structure before chain…", path: "tarwin/decisions/ld/ld-024-parse-x-509-certificates-with-strict-allocation-free-ab2d3165")
enum DecisionLD024ParseX509CertificatesWithStrictAB2D3165 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Parse X.509 certificates with strict, allocation-free DER structure before chain validation: exact outer and TBS sequencing, v3 version, matching inner/outer signature AlgorithmIdentifier encodings, issuer/subject/validity/SPKI positions, octet-aligned signature and key BIT STRINGs, and ordered optional unique identifiers/extensions. This is structural evidence only, not signature, validity-period, purpose, revocation or trust validation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TIR section 29.4 requires issuer/subject chaining, leaf subject equality and verification over exact `TBSCertificate` bytes. Those checks cannot be performed on unparsed Base64 text. A strict borrowing DER parser preserves exact encoded fields without introducing allocation into loader admission.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 882, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

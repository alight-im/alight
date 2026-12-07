import DocKit

/// DocKit conversion of `LD-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-043 — Validate issuer and subject unique identifiers as strict DER BIT STRING contents…", path: "tarwin/decisions/ld/ld-043-validate-issuer-and-subject-unique-identifiers-as-strict-d155b2a9")
enum DecisionLD043ValidateIssuerAndSubjectUniqueIdentifiersD155B2A9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate issuer and subject unique identifiers as strict DER BIT STRING contents whenever they appear in an X.509 certificate: the contents must be nonempty, the unused-bit count at most seven, an empty bit string must have zero unused bits, and all padding bits in the final content byte must be zero. Unique identifiers remain unused as identity or trust evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TIR certificate chains use DER-encoded X.509 certificates; accepting malformed unique identifiers would weaken the strict structural evidence boundary and let noncanonical signed certificate bytes through. Validating the bit-string contents does not assign them identity semantics the certificate profile does not use.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1023, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

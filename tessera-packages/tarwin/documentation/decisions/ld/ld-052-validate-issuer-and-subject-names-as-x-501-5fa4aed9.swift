import DocKit

/// DocKit conversion of `LD-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-052 — Validate issuer and subject Names as X.501 distinguished-name structure during strict…", path: "tarwin/decisions/ld/ld-052-validate-issuer-and-subject-names-as-x-501-5fa4aed9")
enum DecisionLD052ValidateIssuerAndSubjectNamesAs5FA4AED9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate issuer and subject Names as X.501 distinguished-name structure during strict certificate parsing: every RDN is a nonempty SET of AttributeTypeAndValue SEQUENCEs, each attribute type is a minimally encoded OBJECT IDENTIFIER followed by exactly one value, and multivalued RDN components are in DER ascending encoded order. Name bytes remain identity evidence only through exact issuer/subject comparison.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TIR certificate chains use DER-encoded X.509 certificates. Treating Names as opaque sequences would admit malformed or noncanonical signed certificate bytes even though strict certificate parsing already validates the surrounding TBSCertificate fields; validating structure does not assign any name attribute semantic authority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1032, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

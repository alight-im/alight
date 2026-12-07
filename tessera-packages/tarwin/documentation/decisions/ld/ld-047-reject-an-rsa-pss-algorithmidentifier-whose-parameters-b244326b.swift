import DocKit

/// DocKit conversion of `LD-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-047 — Reject an RSA-PSS AlgorithmIdentifier whose parameters carry an explicit trailer field.", path: "tarwin/decisions/ld/ld-047-reject-an-rsa-pss-algorithmidentifier-whose-parameters-b244326b")
enum DecisionLD047RejectAnRsaPssAlgorithmidentifierWhoseB244326B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Reject an RSA-PSS AlgorithmIdentifier whose parameters carry an explicit trailer field. The TIR profile fixes the field to the ASN.1 DEFAULT `trailerBC` value 1, so DER requires it to be absent; nondefault values were already outside the profile.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TIR §29.4 admits DER X.509 certificates and RSA-PSS only with trailer field 1. Accepting an explicit encoding of that default admits non-DER certificate bytes and multiple encodings of the same security parameters inside signed evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1027, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

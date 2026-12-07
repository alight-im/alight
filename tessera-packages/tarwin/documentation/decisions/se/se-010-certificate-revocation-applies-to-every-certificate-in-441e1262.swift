import DocKit

/// DocKit conversion of `SE-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-010 — Certificate revocation applies to every certificate in both halves of a hybrid chain…", path: "tarwin/decisions/se/se-010-certificate-revocation-applies-to-every-certificate-in-441e1262")
enum DecisionSE010CertificateRevocationAppliesToEveryCertificate441E1262 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Certificate revocation applies to every certificate in both halves of a hybrid chain under one externally established signer role. The same signer-role namespace is used for the Ed25519 and ML-DSA-65 halves; a listed certificate serial rejects the chain regardless of signature validity.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.3 revokes certificate serial numbers by trust-store role while §7 requires hybrid certificate chains. It does not say whether revocation is per half or per signer. One signer is one trust-store identity even when represented by hybrid algorithms, so splitting revocation by algorithm would allow the same revoked signer to re-enter through the other half.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 508, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

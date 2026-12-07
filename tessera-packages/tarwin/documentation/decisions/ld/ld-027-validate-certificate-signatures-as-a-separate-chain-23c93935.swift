import DocKit

/// DocKit conversion of `LD-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-027 — Validate certificate signatures as a separate chain-validation phase using…", path: "tarwin/decisions/ld/ld-027-validate-certificate-signatures-as-a-separate-chain-23c93935")
enum DecisionLD027ValidateCertificateSignaturesAsASeparate23C93935 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate certificate signatures as a separate chain-validation phase using caller-supplied primitive evidence: verify every nonroot certificate over its complete DER TBSCertificate with the next certificate key, then verify the root self-signature with the root key; expose exact issuer-key byte ranges to the verifier; implement the QEMU W0 Ed25519 and ML-DSA-65 certificate verifier using the existing no-secret primitive implementations while rejecting RSA/ECDSA until those primitives exist. The real signed QEMU chain must pass end-to-end cryptographic validation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TIR section 29.4 requires certificate-signature verification including the root self-signature. Keeping orchestration in the loader and primitive ownership in W0 preserves allocation-free layering and prevents unimplemented algorithms from being treated as valid.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 883, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `SE-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-004 — Attestation verification binds the verifier nonce, the complete measured-boot state…", path: "tarwin/decisions/se/se-004-attestation-verification-binds-the-verifier-nonce-the-d44609c3")
enum DecisionSE004AttestationVerificationBindsTheVerifierNonceD44609C3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Attestation verification binds the verifier nonce, the complete measured-boot state, certified/standard root and measured developer/debug modes before accepting the quote or identity chain.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A valid signature over different platform state is not evidence for the installation being attested.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 502, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

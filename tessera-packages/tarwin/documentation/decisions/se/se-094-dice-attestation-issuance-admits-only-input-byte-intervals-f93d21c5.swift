import DocKit

/// DocKit conversion of `SE-094` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-094 — DICE attestation issuance admits only input byte intervals disjoint from its output.…", path: "tarwin/decisions/se/se-094-dice-attestation-issuance-admits-only-input-byte-intervals-f93d21c5")
enum DecisionSE094DiceAttestationIssuanceAdmitsOnlyInputF93D21C5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        DICE attestation issuance admits only input byte intervals disjoint from its output. `diceLayerPublicKey` proves the CDI disjoint from the public-key output; `issueDiceLayerCertificate` proves the issuer CDI and subject public key disjoint from the whole certificate output before writing its first byte; `writeDiceEvidence` proves the leaf CDI, certificate chain and transcript disjoint from the whole evidence output before writing its header. Intervals that merely touch end to start remain valid. Every overlap is a write-nothing refusal, not an in-place operation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        SE-075 and SE-079 fixed aliasing for sealed storage and keyring operations, but the DICE issuance path still copied certificate bytes forward and, more importantly, used the CDI for signing after earlier output bytes had been written. An overlapped output could therefore destroy the secret input before key derivation or make the copied chain depend on addresses rather than only on the evidence inputs. Refusing overlap keeps the operation exact without admitting copy-in-place semantics; inputs already fully consumed before output begins are checked as well so the contract does not depend on the current implementation's pass order. Tests: `testCertificateIssuanceRefusesOverlappingSecretAndOutputBeforeWriting`, `testEvidenceIssuanceRefusesOverlappingSecretAndOutputBeforeWriting`, `testEvidenceIssuanceRefusesOverlappingCertificateInputAndOutputBeforeWriting`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 91, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

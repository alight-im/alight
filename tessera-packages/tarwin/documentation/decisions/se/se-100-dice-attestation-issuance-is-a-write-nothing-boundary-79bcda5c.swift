import DocKit

/// DocKit conversion of `SE-100` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-100 — DICE attestation issuance is a write-nothing boundary on every failure, not only on…", path: "tarwin/decisions/se/se-100-dice-attestation-issuance-is-a-write-nothing-boundary-79bcda5c")
enum DecisionSE100DiceAttestationIssuanceIsAWrite79BCDA5C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        DICE attestation issuance is a write-nothing boundary on every failure, not only on overlap. `issueDiceLayerCertificate` signs into the signature's canonical trailing position before copying the subject public key and measurement count, and `writeDiceEvidence` writes the quote signature into its canonical trailing position before the header magic, layer count and certificate chain copies. The signature computation is the operation's only fallible step once the shape and disjointness guards pass: key derivation refuses a CDI that is not exactly 32 bytes before any output byte exists, and the copies that follow a successful signature cannot fail. A malformed argument, overlapping input or unusable CDI therefore leaves every output byte unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        SE-094 made DICE issuance refuse overlapping inputs before writing, but the operations still copied their infallible header fields before deriving the signing key. An issuer CDI of the wrong length passed the shape guards, so the refusal came after subject-key, count, header or certificate bytes had already been written, and a caller could distinguish a key-derivation refusal from a shape refusal by the bytes left behind. Ordering the one fallible step first needs no allocation or second copy because the signature already belongs to the trailing position of the canonical output. Tests: `testCertificateIssuanceWithUnusableIssuerCDIWritesNothing`, `testEvidenceIssuanceWithUnusableCDIWritesNothing`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 40, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

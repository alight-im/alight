import DocKit

/// DocKit conversion of `LD-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-030 — Implement allocation-free RSA and ECDSA certificate-signature primitives in W0…", path: "tarwin/decisions/ld/ld-030-implement-allocation-free-rsa-and-ecdsa-certificate-7b063572")
enum DecisionLD030ImplementAllocationFreeRsaAndEcdsa7B063572 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Implement allocation-free RSA and ECDSA certificate-signature primitives in W0: streaming SHA-256/SHA-384/SHA-512; fixed-limb Montgomery RSA up to 8192 bits with odd bounded public exponents; exact PKCS#1 v1.5 DigestInfo padding; RSA-PSS with matching MGF1 digest, digest-length salt, zero-bit handling and trailer byte; P-256/P-384 point validation, strict ECDSA DER integer scalars, and verification over every issuer key/signature-family combination admitted by the TIR profile. This supersedes the temporary RSA/ECDSA fail-closed gap in LD-027 and LD-028.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TIR section 29.4 accepts RSA PKCS#1/PSS and ECDSA certificate algorithms, so rejecting them would reject conforming chains. Fixed-size caller-owned arithmetic preserves W0's no-allocation boot boundary while exact padding, point and scalar validation prevent malformed encodings from becoming signature evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 886, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

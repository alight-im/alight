import DocKit

/// DocKit conversion of `SE-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-042 — DICE attestation evidence is a fixed binary chain: TDC1, a layer count of 1 through 5…", path: "tarwin/decisions/se/se-042-dice-attestation-evidence-is-a-fixed-binary-chain-8f5e4ffe")
enum DecisionSE042DiceAttestationEvidenceIsAFixed8F5E4FFE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        DICE attestation evidence is a fixed binary chain: `TDC1`, a layer count of 1 through 5, per layer a 32-byte Ed25519 subject key, the number of measurements the certificate covers and a 64-byte signature by the previous key, then a quote signature by the last key. A layer's key seed is HMAC-SHA256 keyed by its CDI over `Tarwin DICE key 1`. A certificate signs `Tarwin DICE layer 1` NUL, its position, the first canonical measurement index, the count, those measurements and the subject key; the quote signs `Tarwin DICE quote 1` NUL and SHA-256 of the SE-020 transcript. The chain root is the device identity key taken from the identity certificate the identity-chain validator accepted. Evidence is valid only if the certificates cover the five section 6.4 measurements exactly once, in SE-012 order.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.6 requires a DICE certificate chain over the boot measurements but fixes no format. Fixed-size fields verify without allocation or a general certificate parser in the kernel. Letting one certificate cover a run of measurements matches BO-013, where tarboot derives one CDI from the boot set and boot configuration together, while still forcing every measurement to be certified. Signing the covered index range and position prevents reordering, omission and reuse of a certificate at another layer; domain-separated messages keep a layer key's certificate and quote signatures from standing in for each other.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1593, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

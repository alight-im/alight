import DocKit

/// DocKit conversion of `SE-082` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-082 — A user's enrolled platform key lives at rest only as the canonical TPK1 enrollment…", path: "tarwin/decisions/se/se-082-a-user-s-enrolled-platform-key-lives-at-f4b92461")
enum DecisionSE082AUserSEnrolledPlatformKeyF4B92461 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A user's enrolled platform key lives at rest only as the canonical `TPK1` enrollment record of `tarwin-security/Sources/TarwinSecurityService/PlatformKeyEnrollment.swift`: magic, zero reserved bytes, the root-certificate DER byte count, the Ed25519 (32-byte) and ML-DSA-65 (1952-byte) leaf public keys, the Ed25519 (64-byte) and ML-DSA-65 (3309-byte) proof signatures, and the DER bytes, all integers little-endian, the DER count bounded to 1 through 8,192. Both proof halves sign the one domain-separated canonical transcript — the domain string, the header, both public keys and the DER bytes — so enrollment is proof of possession of the enrolled pair at enrollment time, and the transcript writer is public because the key holder signing an enrollment cannot otherwise know what to sign. Enrollment is admitted only on standard installations; a certified installation refuses before any validation cost. Every input is validated before the first output byte — bounds, exact lengths, disjointness of every input interval from the output and the hybrid proof itself — so a refusal writes nothing. At rest the bytes are input, never evidence: `validEnrolledPlatformKey` revalidates the whole record on every read, canonical shape first so a malformed record costs nothing, then both proof halves, and a tampered key, count or certificate byte is indistinguishable from corruption.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 25.5 rule 2 lets the user of a standard installation enroll their own platform key as the release key of every security mechanism, but fixes no at-rest form, no admission rule and no failure behavior, while the boot chain (`socEnrolledSignerClass`) compares a chain root byte-for-byte against the enrolled root and LD-028 requires both leaf public keys to equal independently enrolled raw keys — so the record carries exactly those byte strings and nothing else. The proof of possession binds the enrollment to control of the enrolled pair, which keeps a corrupted or spliced record from ever becoming boot evidence; without it a malformed enrollment could only be detected by the boot chain failing closed at the next boot. Measurement binding rather than at-rest authentication covers substitution, because section 6.4 measures what the boot chain actually trusts and section 25.5 rule 3 surfaces it in attestation. Tests: `PlatformKeyEnrollmentTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 177, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

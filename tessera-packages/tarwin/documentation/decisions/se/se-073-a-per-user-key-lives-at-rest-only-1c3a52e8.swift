import DocKit

/// DocKit conversion of `SE-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-073 — A per-user key lives at rest only as the canonical TUK1 enrollment record of…", path: "tarwin/decisions/se/se-073-a-per-user-key-lives-at-rest-only-1c3a52e8")
enum DecisionSE073APerUserKeyLivesAt1C3A52E8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A per-user key lives at rest only as the canonical `TUK1` enrollment record of `tarwin-security/Sources/TarwinSecurityService/UserKeys.swift`: magic, iteration count, key class byte, zero reserved bytes, the 16-byte salt and the wrapped key, all integers little-endian. The user's credential becomes a key only through `userCredentialStretch` (`tarwin-security/Sources/TarwinSecurity/UserCredential.swift`), one-output-block PBKDF2-HMAC-SHA-256 with the salt and a big-endian block counter as the first input and the running XOR accumulation over the iteration count; the platform admits only counts from 1,000 to 4,000,000. Enrollment and unlock install the stretched key in the kernel keyring as a `wrapping` key only for the one wrap or unlock and destroy it on every path, so no credential-derived key outlives its operation; a wrong credential produces a wrong wrapping key, whose AES unwrap failure is indistinguishable from tampered record bytes, and both leave no user key behind. Record-shape validation runs before any stretching, so a malformed record costs nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 25.7 unlocks per-user keys by the user's credential through the security service but does not fix the credential derivation, the at-rest form or the failure behavior. Iterated HMAC-SHA-256 with a per-user salt makes one guess cost the full count and one user's work useless against another; the count floor keeps guessing expensive while the ceiling keeps an attacker-controlled record from turning an unlock into unbounded work. The wrong-key-equals-corruption rule means an attacker learns nothing about whether the credential or the bytes were wrong. Tests: `UserCredentialStretchTests` (against independently derived PBKDF2-HMAC-SHA-256 vectors), `UserKeyEnrollmentTests`; benchmark: `testUnlockCostDoesNotGrowWithKeyringOccupancy`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 247, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

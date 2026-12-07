import DocKit

/// DocKit conversion of `LD-113` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-113 — Native-image authentication is a single fixed-storage composition, not a…", path: "tarwin/decisions/ld/ld-113-native-image-authentication-is-a-single-fixed-storage-8ecb73e6")
enum DecisionLD113NativeImageAuthenticationIsASingle8ECB73E6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Native-image authentication is a single fixed-storage composition, not a caller-assembled sequence of independent checks. `authenticateNativeImageSignature` recomputes the canonical note-1 build identity from the immutable image before using it, validates both certificate chains and revocations at one time instant, extracts the leaf keys from those validated chains and requires both Ed25519 and ML-DSA-65 image signatures over the exact native transcript. `inspectAuthenticatedSigningCandidateForExecution` carries the structural validation root forward rather than hashing the immutable image twice, then applies target, train, entitlement, finalization and signer-matrix admission. The trust-store callback returns the signer class for the exact decoded common root; callers never supply a class separately.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7 makes signature verification part of loading and §25.3 combines code signing, revocation, expiry, purpose, trust anchors and installation policy, but does not state the kernel API boundary. Leaving composition to each caller permits a valid chain to be paired with keys or a signer class from another chain, or a structural build-ID check to stand in for authentication. Returning the class only after root decoding keeps authority independent of image-controlled bytes while fixed caller-pinned scratch preserves §8.2’s no-allocation kernel rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1631, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

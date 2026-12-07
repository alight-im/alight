import DocKit

/// DocKit conversion of `SE-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-041 — Kernel-held Ed25519 keys sign with arithmetic separate from the verifier's: sixteen…", path: "tarwin/decisions/se/se-041-kernel-held-ed25519-keys-sign-with-arithmetic-separate-7ee57181")
enum DecisionSE041KernelHeldEd25519KeysSignWith7EE57181 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel-held Ed25519 keys sign with arithmetic separate from the verifier's: sixteen 16-bit limbs in signed 64-bit words, mask-based selection, and a scalar multiplication that performs the same 256 additions and 256 doublings for every scalar (the TweetNaCl method). A signing key is not copyable, has no accessor for its scalar or nonce prefix, and exists only while lent by `withEd25519SigningKey`, which erases it; intermediate secrets are overwritten through a never-inlined store routine.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.7 keeps keys inside the kernel and section 25.8 forbids secret-dependent behavior; the existing verification arithmetic branches on its operands, which is sound only for public inputs, so reusing it for signing would leak the scalar through timing. A uniform ladder is the safest construction; a fixed-base table would be faster but indexes memory by secret digits. Signing is per attestation and per boot layer, not a hot path. The erase routine avoids the `_Volatile` module because other packages' embedded gates compile these sources directly without that feature flag.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1592, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

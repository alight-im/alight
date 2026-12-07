import DocKit

/// DocKit conversion of `MM-230` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-230 — Swap frames are authenticated before decryption with XChaCha20/Poly1305 in the RFC 8439…", path: "tarwin/decisions/mm/mm-230-swap-frames-are-authenticated-before-decryption-with-eece2a0f")
enum DecisionMM230SwapFramesAreAuthenticatedBeforeDecryptionEECE2A0F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Swap frames are authenticated before decryption with XChaCha20/Poly1305 in the RFC 8439 composition: the first 32 keystream bytes at counter zero are the one-time Poly1305 key, payload encryption begins at counter one, and the message is the fixed-width metadata block `TSWAUTH1`, compressed and logical byte counts, tag-inclusion bit and codec followed directly by the ciphertext. The 16-byte authenticator is stored only in the kernel-owned `SwapSlot`; verification compares all 16 bytes without an early exit and happens before ciphertext is copied or decrypted. A wrong key, changed ciphertext byte or inconsistent metadata leaves the swap publication intact and the output untouched.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.7 requires swap to be encrypted with a per-boot key but does not name an authentication construction or place to carry a tag. Unauthenticated stream encryption would let modified ciphertext become attacker-controlled bytes on fault, so authentication is part of the encrypted-swap contract even though the section names encryption. Keeping the authenticator in kernel memory leaves the fixed-stride TRFS swap-slot layout and its interfaces unchanged; the ledger is already the authoritative metadata whose loss makes ciphertext unusable after boot. Fixed-width metadata makes the MAC input unambiguous without a variable-length serialization format. Tests `poly1305MatchesRFC8439Vector` and `swapFrameWriteReadRoundTripAndValidation`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2703, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

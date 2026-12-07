import DocKit

/// DocKit conversion of `SE-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-046 — Keyring derivation is HKDF-SHA-256 (RFC 5869) with the salt Tarwin keyring derive 1 and…", path: "tarwin/decisions/se/se-046-keyring-derivation-is-hkdf-sha-256-rfc-5869-08f13b45")
enum DecisionSE046KeyringDerivationIsHkdfSha25608F13B45 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Keyring derivation is HKDF-SHA-256 (RFC 5869) with the salt `Tarwin keyring derive 1` and information of the child's class byte followed by the caller's context. A file-system volume key is the `storagePair` derived from its parent with the canonical volume context (`writeFilesystemVolumeKeyContext`); a derived pair whose halves are equal is refused. Wrapping is the AES key wrap of RFC 3394 under AES-256, keyed not by the wrapping key itself but by HKDF of it (salt `Tarwin keyring wrap 1`) with the wrapped key's class byte, so a wrapped key unwraps only as the class it was wrapped as. A per-user key is held as its wrapped form (`installLocked`) and becomes usable only when `unlock` unwraps it under a wrapping key derived from the user's credential; `lock` erases the clear bytes and keeps the wrapped form. AES is computed without tables (the S-box as a field inversion and affine map) and the unwrap integrity check does not branch on secret bytes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.7 says TRFS derives file-system keys and per-user keys are unlocked by the user's credential, but fixes no algorithm. HKDF and the AES key wrap are standard, have published vectors and need no nonce, so the same inputs always rebuild the same volume key and a wrapped key can be stored without a counter. The key wrap has no associated data, so the class is bound through the wrapping key instead; without it, equal-length classes could be confused on unwrap. Table-based AES indexes memory by key bytes, which section 25.8 rules out for kernel secrets; wrapping is per unlock, not per sector, so the slower arithmetic form costs nothing that matters.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2367, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

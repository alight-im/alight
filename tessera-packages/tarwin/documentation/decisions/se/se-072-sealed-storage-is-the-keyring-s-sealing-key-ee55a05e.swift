import DocKit

/// DocKit conversion of `SE-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-072 — Sealed storage is the keyring's sealing key class and the canonical TSD1 blob of…", path: "tarwin/decisions/se/se-072-sealed-storage-is-the-keyring-s-sealing-key-ee55a05e")
enum DecisionSE072SealedStorageIsTheKeyringSEE55A05E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sealed storage is the keyring's `sealing` key class and the canonical `TSD1` blob of `tarwin-security/Sources/TarwinSecurity/SealedStorage.swift`: magic, payload and context lengths, zero flags, the 16-byte nonce, the context, the ciphertext and the tag, all integers little-endian. Inside the keyring a blob's encryption and authentication keys are HKDF-SHA-256 outputs bound to the class byte, the nonce and the context, so one blob's keys serve no other blob, context or use; the payload is AES-256 counter mode over the nonce as initial counter block, the tag HMAC-SHA-256 over the one canonical transcript of magic, lengths, nonce, context and ciphertext. Opening proves the header, the length arithmetic, the stored context against the caller's expectation and the tag in constant time before one plaintext byte is written, and every refusal writes nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 9.4 gives the security resource sealed storage and section 25.7 keeps keys in the kernel, but neither fixes the at-rest format or its failure behavior. Counter mode with a fresh 128-bit random nonce per blob reuses no key stream; binding nonce and context into both the derivation and the tag makes a rewritten header or carried-in blob proof-fail rather than decrypt. The context equality check is the measurement-binding mechanism: a service that seals against one boot state's canonical digest cannot open the blob in another. Tests: `SealedStorageTests`; benchmark: `SealedStorageScaleTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3112, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `MM-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-005 — Swap stream encryption is XChaCha20 with a per-boot key, monotonic per-segment nonces and no nonce reuse.", path: "tarwin/decisions/mm/mm-005-swap-stream-encryption-is-xchacha20-with-a-per-04e3e255")
enum DecisionMM005SwapStreamEncryptionIsXchacha20With04E3E255 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Swap stream encryption is XChaCha20 with a per-boot key, monotonic per-segment nonces and no nonce reuse. TRFS block placement and durability stay in the storage owner.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.7 names encryption and key lifetime but no cipher. XChaCha20 has a large nonce space and no key reuse across boots.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 594, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
